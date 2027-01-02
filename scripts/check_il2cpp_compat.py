"""Read-only arm64 UnityFramework and IL2CPP metadata compatibility checks."""
import argparse
from collections import Counter
import json
from pathlib import Path
from xml.parsers.expat import ExpatError
import plistlib
import re
import struct
import sys
import zipfile
import zlib

FRAMEWORK = "Frameworks/UnityFramework.framework/UnityFramework"
METADATA = "Data/Managed/Metadata/global-metadata.dat"
FILES = ("Info.plist", FRAMEWORK, METADATA)
LIMITS = dict(zip(FILES, (4 << 20, 768 << 20, 256 << 20)))


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_entry(stream, key, size):
    require(0 < size <= LIMITS[key], f"{key} 大小异常 ({size})")
    data = stream.read(size + 1)
    require(len(data) == size, f"{key} 长度错误")
    return data


def local_entries(path):
    """Missing central directory: seek over unrelated entries, never scan payloads."""
    result = {}
    app = None
    with path.open("rb") as stream:
        while len(result) < len(FILES):
            header = stream.read(30)
            if header[:4] != b"PK\x03\x04" or len(header) != 30:
                break
            flags, method, crc, packed, size, n, extra = struct.unpack_from("<HH4xIIIHH", header, 6)
            require(not flags & 9 and max(size, packed) < 0xffffffff,
                    "IPA 中央目录缺失，无法处理加密、数据描述符或 ZIP64 本地条目")
            name = stream.read(n).decode("utf-8" if flags & 2048 else "cp437")
            stream.seek(extra, 1)
            match = re.fullmatch(r"(Payload/[^/]+\.app/)(.+)", name)
            if not match or match[2] not in FILES:
                stream.seek(packed, 1)
                continue
            app = app or match[1]
            key = match[2]
            require(app == match[1] and key not in result, "IPA 本地条目冲突")
            info = zipfile.ZipInfo(name)
            info.compress_type, info.compress_size, info.file_size, info.CRC = method, packed, size, crc
            with zipfile.ZipExtFile(stream, "r", info) as entry:
                result[key] = read_entry(entry, key, size)
    require(len(result) == 3, "IPA 中央目录损坏，缺少 " + ", ".join(set(FILES) - result.keys()))
    return result


def inputs(path, target):
    if path.is_dir():
        data = {}
        for key in FILES:
            file = path / key
            if not file.exists() and path.suffix.lower() != ".app":
                file = path / Path(key).name
                if key == "Info.plist" and not file.exists():
                    continue
            with file.open("rb") as stream:
                data[key] = read_entry(stream, key, file.stat().st_size)
    else:
        try:
            archive = zipfile.ZipFile(path)
        except zipfile.BadZipFile:
            target["archive_notice"] = "IPA 中央目录不可读，仅按本地头校验三项长度与 CRC，无法确认整包完整性"
            data = local_entries(path)
        else:
            data = {}
            with archive:
                names = Counter(archive.namelist())
                apps = [n[:-10] for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
                require(len(apps) == 1, "IPA 需唯一 Payload/*.app/Info.plist")
                for key in FILES:
                    name = apps[0] + key
                    require(names[name] == 1, f"IPA 缺失或重复 {name}")
                    with archive.open(name) as entry:
                        data[key] = read_entry(entry, key, archive.getinfo(name).file_size)
    info = plistlib.loads(data["Info.plist"]) if "Info.plist" in data else {}
    require(isinstance(info, dict), "Info.plist 格式错误")
    target.update(version=str(info.get("CFBundleShortVersionString", "?")),
                  build=str(info.get("CFBundleVersion", "?")),
                  bundleId=str(info.get("CFBundleIdentifier", "?")))
    return data[FRAMEWORK], data[METADATA]


def cstring(data, pos, end):
    require(0 <= pos < end, "字符串索引越界")
    stop = data.find(b"\0", pos, end)
    require(stop >= 0, "字符串缺少 NUL 终止")
    return data[pos:stop].decode("utf-8"), stop + 1


def uleb(data, pos, end):
    value = 0
    for shift in range(0, 64, 7):
        require(pos < end, "ULEB128 截断")
        byte = data[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128 and value < 1 << 64:
            return value, pos
    raise ValueError("ULEB128 溢出")


def export_trie(data):
    pending = [(0, "")]
    seen, exports = set(), set()
    while pending:
        pos, prefix = pending.pop()
        require(pos not in seen and pos < len(data), "导出 trie 环路或偏移越界")
        seen.add(pos)
        size, pos = uleb(data, pos, len(data))
        end = pos + size
        require(end < len(data), "导出 trie 节点截断")
        if size:
            flags, pos = uleb(data, pos, end)
            if flags & 0x08:  # EXPORT_SYMBOL_FLAGS_REEXPORT
                _, pos = uleb(data, pos, end)  # ordinal
                _, pos = cstring(data, pos, end)  # imported name
            elif flags & 0x10:  # EXPORT_SYMBOL_FLAGS_STUB_AND_RESOLVER
                _, pos = uleb(data, pos, end)  # stub_offset
                _, pos = uleb(data, pos, end)  # resolver_offset
            else:
                _, pos = uleb(data, pos, end)  # address
            require(pos == end, "导出 trie 终端长度错误")
            exports.add(prefix.removeprefix("_"))
        pos = end + 1
        for _ in range(data[end]):
            edge, pos = cstring(data, pos, len(data))
            child, pos = uleb(data, pos, len(data))
            require(edge and len(prefix) + len(edge) <= 16384, "导出 trie 边异常")
            pending.append((child, prefix + edge))
    return exports


def arm64(data):
    magic, count = struct.unpack_from(">II", data)
    if magic not in (0xcafebabe, 0xcafebabf, 0xbebafeca, 0xbfbafeca):
        return data
    endian = ">" if magic >> 16 == 0xcafe else "<"
    arch = struct.Struct(endian + ("IIQQII" if magic in (0xcafebabf, 0xbfbafeca) else "IIIII"))
    end = 8 + count * arch.size
    require(end <= len(data), "FAT 表截断")
    for i in range(count):
        cpu, _, start, size, *_ = arch.unpack_from(data, 8 + i * arch.size)
        if cpu == 0x100000c:
            require(end <= start and start + size <= len(data), "arm64 slice 越界")
            return data[start:start + size]
    raise ValueError("FAT 缺少 arm64")


def macho(binary, target):
    data = arm64(binary)
    magic, cpu, _, kind, count, size, _, _ = struct.unpack_from("<8I", data)
    require((magic, cpu, kind) == (0xfeedfacf, 0x100000c, 6), "需要 arm64 64-bit MH_DYLIB")
    target["arch"] = "arm64"
    pos, end = 32, 32 + size
    require(end <= len(data), "Mach-O 加载命令截断")
    trie = symbols = None
    code = {}
    for _ in range(count):
        cmd, length = struct.unpack_from("<II", data, pos)
        minimum = {0x19: 72, 0x2c: 24, 0x80000033: 16, 2: 24}.get(cmd, 8)
        require(length >= minimum and length % 8 == 0 and pos + length <= end, "加载命令长度错误")
        if cmd == 0x2c:
            target["cryptid"], = struct.unpack_from("<I", data, pos + 16)
            require(target["cryptid"] == 0, f"UnityFramework 已加密 cryptid={target['cryptid']}")
        elif cmd == 0x19:
            sections, = struct.unpack_from("<I", data, pos + 64)
            require(72 + 80 * sections <= length, "section 表越界")
            for i in range(sections):
                section, segment, _, n, off = struct.unpack_from("<16s16sQQI", data, pos + 72 + i * 80)
                name = section.rstrip(b"\0")
                if name in (b"__text", b"il2cpp") and segment.rstrip(b"\0") == b"__TEXT":
                    require(end <= off and off % 4 == 0 and off + n <= len(data), "__text 越界或未对齐")
                    require(name.decode() not in code, "重复代码节")
                    code[name.decode()] = (off, off + n)
        elif cmd == 0x80000033:
            off, n = struct.unpack_from("<II", data, pos + 8)
            require(off + n <= len(data), "导出 trie 越界")
            trie = data[off:off + n]
        elif cmd == 2:
            symbols = struct.unpack_from("<4I", data, pos + 8)
        pos += length
    require(pos == end and "__text" in code, "加载命令长度错误或缺少 __TEXT,__text")
    require("cryptid" in target, "缺少 LC_ENCRYPTION_INFO_64")
    if trie:
        exports = export_trie(trie)
        target["exports"] = "LC_DYLD_EXPORTS_TRIE"
    else:
        require(symbols, "缺少导出 trie 和 LC_SYMTAB")
        off, count, strings, n = symbols
        require(off + 16 * count <= len(data) and strings + n <= len(data), "LC_SYMTAB 越界")
        exports = set()
        for i in range(count):
            name, flags = struct.unpack_from("<IB", data, off + 16 * i)
            if flags in (0x03, 0x0f, 0x0b):  # public N_ABS, N_SECT, N_INDR
                exports.add(cstring(data, strings + name, strings + n)[0].removeprefix("_"))
        target["exports"] = "LC_SYMTAB"
    return exports, data, code


# v39: 31 (offset, byte size, element count) descriptors. Zero denotes variable data.
STRIDES = (4, 0, 0, 24, 20, 32, 12, 12, 1, 12, 12, 12, 14, 4, 16, 4,
           4, 4, 8, 82, 36, 68, 8, 4, 0, 8, 4, 8, 0, 0, 4)
TYPE = struct.Struct("<5IhI8i8HII")
METHOD = struct.Struct("<IH24xH")
FIELD = struct.Struct("<I8x")


def metadata(data, target):
    magic, version = struct.unpack_from("<II", data)
    require(magic == 0xfab11baf, "global-metadata.dat magic 错误")
    target["metadata"] = version
    require(version == 39, f"不支持 metadata v{version}，仅支持 v39")
    end = 8 + 12 * len(STRIDES)
    tables = []
    for i, stride in enumerate(STRIDES):
        start, size, count = struct.unpack_from("<III", data, 8 + i * 12)
        require((not size or start >= end) and start + size <= len(data), f"v39 表 {i} 重叠或越界")
        require(not stride or size == stride * count, f"v39 表 {i} stride 不符")
        tables.append((start, count, start + size))
        end = max(end, start + size)
    strings, _, limit = tables[2]
    require(strings < limit and data[limit - 1] == 0, "字符串表缺少 NUL")

    def string(index):
        return cstring(data, strings + index, limit)[0]

    def span(table, first, count):
        offset, total, _ = tables[table]
        require(not count or 0 <= first <= total - count, f"v39 表 {table} 索引越界")
        return range(offset + first * STRIDES[table], offset + (first + count) * STRIDES[table], STRIDES[table])

    rows = list(TYPE.iter_unpack(memoryview(data)[tables[19][0]:tables[19][2]]))
    target.update(types=len(rows), methods=tables[5][1], fields=tables[11][1])
    parents = {}
    for i, row in enumerate(rows):
        for pos in span(15, row[11], row[19]):
            child, = struct.unpack_from("<I", data, pos)
            require(child < len(rows) and child not in parents and rows[child][3] == row[2],
                    "嵌套类型索引或声明类型错误")
            parents[child] = i

    def qualified(i):
        parts = []
        while True:
            row = rows[i]
            parts.append(string(row[0]))
            namespace = string(row[1])
            if i not in parents:
                require(row[3] == 0xffffffff, "缺少嵌套类型映射")
                return (namespace + "." if namespace else "") + "+".join(reversed(parts))
            require(len(parts) < 128, "嵌套类型环路或过深")
            i = parents[i]

    index = {}
    require(rows, "v39 缺少类型定义")
    fields = bytearray(tables[11][1])
    method_count = field_count = 0
    for i, row in enumerate(rows):
        members = set()
        for pos in span(5, row[8], row[15]):
            name, owner, arity = METHOD.unpack_from(data, pos)
            require(owner == i, "方法声明类型不符")
            members.add(f"{string(name)}/{arity}")
        for pos in span(11, row[7], row[17]):
            members.add(string(FIELD.unpack_from(data, pos)[0]))
        method_count += row[15]
        field_count += row[17]
        if row[17]:
            fields[row[7]:row[7] + row[17]] = b"\1" * row[17]
        index.setdefault(qualified(i), []).append(members)
    require(method_count == tables[5][1] and field_count == len(fields) and all(fields), "方法或字段总数不符")
    return index


# BindUnity returns NO on the first missing UNITY_API binding. The other
# dlsym calls have independent feature guards (including ReplayMethod).
BINDINGS = """
domain_get domain_get_assemblies assembly_get_image class_from_name class_get_type
class_from_type class_is_assignable_from class_is_inited class_get_name class_get_parent
class_is_valuetype class_get_rank class_get_element_class class_value_size
class_get_field_from_name class_get_method_from_name class_get_methods method_get_name
method_get_param_count method_get_param method_get_flags method_get_class method_get_return_type
type_get_object field_get_flags field_get_offset field_get_type field_get_value_object
field_static_get_value runtime_invoke object_get_class object_get_virtual_method object_new
object_unbox value_box string_new string_length string_chars array_new array_length
array_object_header_size gchandle_new gchandle_get_target gchandle_free thread_current
""".split()
GUARDED = {
    "field_set_value_object": "UnityRuntime.m",
    "gc_wbarrier_set_field": "UnityRuntime.m",
    "field_set_value": "DisplayTuning.m, NativeReplayEngine.m",
    "type_is_byref": "TooltipExtras.m",
    "method_get_object": "NativeReplayEngine.m",
    "method_get_from_reflection": "NativeReplayEngine.m",
}
PATTERNS = {
    "Invoke/0": ("UnityRuntime.m:728, GameFrameCoordinator.m:376, GameEncounters.m:1873, CombatStatus.m:281",
                 (0xf9400c02, 0xf9402008, 0xf9401401, 0xaa0803e0, 0xd61f0040)),
    "Invoke/1": ("CombatStatus.m:310", (0xf9400c03, 0xf9402008, 0xf9401402, 0xaa0803e0, 0xd61f0060)),
    "Trigger+25": ("CombatStatus.m:327", (0xf9400c09, 0xf9402008, 0xf9401401, 0xaa0803e0, 0x1e204100, 0xd63f0120)),
    "vtable": ("GameEncounters.m:3571, RunMessageHooks.m:71, TooltipDock.m:554",
               (0xf9400008, 0x7940a269, 0x8b091108, 0x91050108, 0xf9400114)),
}
CAVEAT = "静态指令序列存在，方法入口需运行时核验"

# Owner followed by fields or method/arity. '+' is nested, '|' ordered
# alternatives, '?' a guarded feature. Each row must resolve on one type.
# Required rows include the frame loop and interception points, even when
# the native installer can safely abandon a hook on an incompatible build.
CONTRACTS = {
    "D1Presentation": {
        "GameFrameCoordinator.m": """
SearchOpponentTransition|TheBazaar.SearchOpponentTransition get_IsInTransition/0
TheBazaar.Data get_NewDayTransitionController/0
NewDayTransitionController|TheBazaar.NewDayTransitionController get_IsActive/0
""",
        "NotoFallback.m": """
TheBazaar.Localization.NotoFontFallbackRuntime _configuration
TheBazaar.Localization.FontFallbackConfiguration TryGetRuleForLocale/2
TheBazaar.Localization.FontFallbackConfiguration+LocaleFallbackRule get_NotoSansFallbacksOrdered/0 get_NotoSerifFallbacksOrdered/0 MatchesLanguageCode/1 get_IsDefault/0
UnityEngine.AddressableAssets.AssetReference get_Asset/0
UnityEngine.Object op_Implicit/1
TMPro.TMP_FontAsset get_atlasPopulationMode/0 get_isMultiAtlasTexturesEnabled/0 set_isMultiAtlasTexturesEnabled/1
TMPro.AtlasPopulationMode Dynamic
System.Type get_IsByRef/0
""",
    },
    "D1Haptics": {
        "HapticsObserver.m": """
UnityEngine.Time get_frameCount/0 get_deltaTime/0
TheBazaar.Events CardStoppedMoving ItemMoveCancelled CardDealtSimEvent CardEnchantedSimEvent CardFusedSimEvent EffectTriggered PlayerHealthChanged SandstormCountdownStarted SandstormStarted CombatantDied ?TournamentSpectateStarted ReplayStarted RecapStarted
TheBazaar.EffectTriggeredEvent get_Data/0
TheBazaar.PlayerHealthChangedEvent get_Update/0 get_CombatantId/0
TheBazaar.CombatActionData get_SourceCard/0 HealthBefore HealthAfter
BazaarGameShared.Infra.Messages.CombatSimEvents.CombatSimPlayerHealthAdjustment Amount DamageType IsCrit
TheBazaar.CombatSimHandler get_SpeedMultiplier/0
BoardManager get_SocketConnectionLost/0 get_IsRecapViewOpen/0 get_IsPlayingUpgradeOrFuseAnimation/0
GameServiceManager get_GamePaused/0
CardController boardSection CardAction/0 get_CardData/0
ItemController OnEnchanted/0
SkillController
TheBazaar.SoundPortraitHandler SoundPortraitAppear/1
TheBazaar.SoundRewardHandler PlayRewardAppear/1
TheBazaar.BaseCardBoardAnimationController ?PlayCardDealVFX/2
TheBazaar.Game.Cards.Animation.BaseCardRevealAnimationDriver Play/3
TheBazaar.Game.Cards.CardVFXController PlayCardVFX/1 PlayCardUpgradeVFX/0
TheBazaar.EncounterCardClickPresentation PlayClickPresentation/0
UnityEngine.Playables.PlayableDirector get_state/0 get_playableAsset/0
TheBazaar.SkillPurchaseAnimationDriver Play/3
TheBazaar.SkillPresentationManager PlayUpdateImpact/1 get_SelectedPresentationType/0
TheBazaar.Game.Cards.Animation.CardPlayerCarpetAnimationDriver Play/2
TheBazaar.Game.Cards.Animation.CardStashAnimationDriver Play/1
TheBazaar.HitStunAVFXMod StartHitStunFX/2
TheBazaar.AbilityVFX projectile get_data/0
Projectile get_TravelTime/0
TheBazaar.LevelUpVisualController StartLevelUp/0 ShouldUseTimeMachine/0
""",
    },
    "RuntimeCore": {
        "UnityRuntime.m": """
System.Delegate method_ptr invoke_impl method_code
System.IntPtr
System.Boolean
System.String
System.Int32
System.Single
System.Reflection.BindingFlags
System.Threading.Thread MemoryBarrier/0
System.Action .ctor/2 Invoke/0
System.Object ToString/0
System.Type GetMethod/2
System.Array SetValue/2
System.Enum Parse/2
UnityEngine.Object FindFirstObjectByType/1|FindObjectOfType/1 Instantiate/3 DestroyImmediate/1
UnityEngine.Component GetComponentsInChildren/2
TheBazaar.AppFramework.Services _serviceMap
""",
        "GameFrameCoordinator.m": """
UnityEngine.Canvas add_preWillRenderCanvases/1 ?add_willRenderCanvases/1
UnityEngine.Canvas+WillRenderCanvases .ctor/2 Invoke/0
UnityEngine.Screen get_width/0 get_height/0
UnityEngine.Camera WorldToScreenPoint/1|WorldToScreenPoint/2
UnityEngine.RectTransform GetWorldCorners/1
UnityEngine.GameObject GetComponent/1
UnityEngine.Component GetComponent/1 GetComponentInParent/1|GetComponentInParent/2
TheBazaar.Data get_Run/0 get_CurrentState/0 get_IsInCombat/0 get_TooltipParentComponent/0
TheBazaar.AppState|AppState get_CurrentState/0
?TheBazaar.EndRunDefeatState
?TheBazaar.EndRunVictoryState
?TheBazaar.ReplayState|ReplayState
?TheBazaar.RunAppState|RunAppState
?TheBazaar.StartRunAppState|StartRunAppState
?TheBazaar.LoadingScreenController|LoadingScreenController
?TheBazaar.UIAppLoadingScreen|UIAppLoadingScreen
?TheBazaar.DataExtensions IsEndOfRunState/1
?SceneLoader|TheBazaar.SceneLoader get_IsTransitioning/0 get_ActiveScene/0
?SearchOpponentTransition|TheBazaar.SearchOpponentTransition get_IsInTransition/0 _canvasGroup
?BetweenSceneController|TheBazaar.BetweenSceneController _baseGroup
?TheBazaar.PopupManager|PopupManager _mobileSkillOverlay
""",
        "RunMessageHooks.m": """
System.Threading.Tasks.Task
TheBazaar.RunInitializedHandler HandleMessage/1
TheBazaar.GameStateHandler HandleMessage/1
TheBazaar.GameSimHandler HandleMessage/1
TheBazaar.CombatSimHandler HandleMessage/1
""",
    },
    "SettingsAndQoL": {
        "GameFrameCoordinator.m": """
?FightMenuDialog|TheBazaar.FightMenuDialog SettingButton|get_SettingButton/0|settingButton|_settingButton fightMenuDialog continueButton
?SettingDialogsView|TheBazaar.SettingDialogsView MainMenuSettingOptionButton|get_MainMenuSettingOptionButton/0|_mainMenuSettingOptionButton HeroSelectSettingOptionButton|get_HeroSelectSettingOptionButton/0|_heroSelectSettingOptionButton
""",
        "GameEncounters.m": """
?OptionsDialogController|TheBazaar.OptionsDialogController|TheBazaar.UIScripts.OptionsDialogController _keywordLegend|_socketEffectLegend|_fastForwardFirstFight|_hideOpponentNamesToggle|_anonymousModeToggle
?PlayerPreferences|TheBazaar.PlayerPreferences get_Data/0|Data
?TheBazaar.UI.Components.ScrollSpyController _scrollRect
?TheBazaar.UIScripts.LocalizableTextComponent|TheBazaar.Utilities.LocalizableTextComponent|LocalizableTextComponent
?UnityEngine.UI.Button m_OnClick
?UnityEngine.UI.Button+ButtonClickedEvent .ctor/0
?UnityEngine.Events.UnityEvent AddListener/1
?UnityEngine.Events.UnityAction .ctor/2 Invoke/0
?UnityEngine.UI.Toggle onValueChanged set_group/1
?UnityEngine.Transform Find/1 SetParent/2 TransformPoint/1 InverseTransformPoint/1 GetChild/1
?UnityEngine.GameObject .ctor/1 AddComponent/1
?TMPro.TMP_Dropdown SetValueWithoutNotify/1 RefreshShownValue/0
""",
        "UnityRuntime.m": """
?TMPro.TMP_Dropdown ClearOptions/0
?TMPro.TMP_Dropdown+OptionData .ctor/0 set_text/1
?TMPro.TMP_Dropdown+DropdownEvent .ctor/0
""",
        "CombatStatus.m": """
TheBazaar.Events CombatStarted CombatEnded ?CombatSimFrameAdvanced ?CombatSpeedChanged
TheBazaar.Events+Event AddListener/2
?TheBazaar.Events+Event`1 AddListener/2 Trigger/1
?TheBazaar.BankToyController
?TheBazaar.FinalBlowSlowDownController
?UnityEngine.Bounds
?UnityEngine.MeshRenderer
?UnityEngine.Vector3
?GameServiceManager|TheBazaar.GameServiceManager PauseOrUnpauseGame/1 boardManager IsTimeLerping
?BoardManager|TheBazaar.BoardManager playerBankAnchor
?TheBazaar.CombatSimHandler get_SpeedMultiplier/0 set_SpeedMultiplier/1
?UnityEngine.Time get_frameCount/0 get_deltaTime/0 get_timeScale/0 set_timeScale/1
?UnityEngine.Camera get_main/0
?UnityEngine.Component GetComponentInChildren/2|GetComponentInChildren/1
""",
    },
    "EncounterAndItemPreviews": {
        "GameEncounters.m": """
BazaarGameClient.Domain.Models.Cards.ItemCard
BazaarGameClient.Domain.Models.Cards.SkillCard
?BazaarGameClient.Domain.Models.Cards.SocketEffect
?BazaarGameClient.Domain.Tooltips.TooltipContext
?BazaarGameShared.Domain.Cards.ICard
?BazaarGameShared.Domain.Cards.Quests.TQuestEntry
?BazaarGameShared.Domain.Cards.Quests.TQuestGroup
?BazaarGameShared.Domain.Core.Types.ECardAttributeType
?BazaarGameShared.Domain.Core.Types.ECardSize
?BazaarGameShared.Domain.Core.Types.ECardTag
?BazaarGameShared.Domain.Core.Types.EEnchantmentType
?BazaarGameShared.Domain.Core.Types.EHiddenTag
?BazaarGameShared.Domain.Core.Types.EPlayerAttributeType
?BazaarGameShared.Domain.Core.Types.ETier
?BazaarGameShared.Domain.Effect.AuraActions.TAuraActionCardModifyAttribute
?BazaarGameShared.Domain.Effect.TCardAura
?BazaarGameShared.Domain.Prerequisites.ITPrerequisite
?BazaarGameShared.Domain.Prerequisites.PrereqContext
?BazaarGameShared.Domain.Runs.IRun
?BazaarGameShared.Domain.Targeting.TTargetCardRandom
?BazaarGameShared.Domain.Targeting.TTargetCardSelf
?BazaarGameShared.Domain.Targeting.TargetingContext
?BazaarGameShared.Domain.Values.ValueContext
?MobileSkillOverlayRowView
?MobileSkillOverlayListBuilder _activeRows _scrollContent _scrollRect
?MobileSkillOverlayEntryView _bindVersion
?System.Guid
?TMPro.TextMeshProUGUI
?TMPro.TextOverflowModes
?TheBazaar.PedestalState
?TheBazaar.Tooltips.HeroLevelTooltipData
?UnityEngine.CanvasGroup
?UnityEngine.UI.Image
TheBazaar.Data ?Entities|get_Entities/0 GetCard/1 GetStatic/0 get_CardAndSkillLookup/0
TheBazaar.CardExtensions CreateCopy/1 BuildAttributeDictionaryForTier/3 ApplyPreviewEnchantment/4
TheBazaar.DTOUtils CreateCard/2
TheBazaar.UI.Tooltips.CardTooltipController StartTooltipFadeIn/0 ?UpdateCardCooldownClock/3 ?_mobileSecondaryTooltipScrollRect ?_lastNewTooltipShownTime ?_heroLevelTooltipViewComponent ?_questDisplayService ?passiveEffectText|passiveEffectObjects ?passiveEffectParentVisibilityControl ?passiveEffectParent ?dividerParent
?TheBazaar.UI.Tooltips.BaseTooltipController fadeInSequence KeepTooltipWithinBounds/0
?TheBazaar.UI.Tooltips.TooltipParentComponent GetCurrentTooltipDataFromCardTooltipController/1
?TheBazaar.Tooltips.CardAndSkillLookup GetCardController/1
?TheBazaar.Tooltips.CardTooltipData .ctor/3
?TheBazaar.Tooltips.TooltipExtensions GetLocalizedText/1
?TheBazaar.Utilities.LocalizableText .ctor/1
?TheBazaar.DataManagement.Json.JsonGameDataManager GetCardById/1
?BazaarGameShared.Domain.Cards.Interfaces.IHasTierData get_Tiers/0
?BazaarGameShared.Domain.Cards.Socket.TCardSocketEffect GetAuraTemplatesByTier/1
?BazaarGameClient.Domain.Tooltips.TooltipBuilder Create/2
?BazaarGameClient.Domain.Models.Cards.Card get_Attributes/0
?CardController _cardState EnterUpgradePreview/0 _isInUpgradePreview get_IsAnyCardDragging/0 ChangeStateAndDeselect/0
?DG.Tweening.TweenExtensions IsActive/1 IsComplete/1 Complete/2
?UnityEngine.Resources FindObjectsOfTypeAll/1
?UnityEngine.InputSystem.Touchscreen get_current/0
?UnityEngine.Input get_touchCount/0
""",
        "ItemPreviewView.m": """
?UnityEngine.UI.LayoutElement
?UnityEngine.Canvas ForceUpdateCanvases/0
?TheBazaar.Utilities.TempoUIUtility ForceRebuildRecursive/1
?UnityEngine.UI.LayoutRebuilder ForceRebuildLayoutImmediate/1
?UnityEngine.GameObject .ctor/2
?TMPro.TMP_Text GetPreferredValues/3 ForceMeshUpdate/2|ForceMeshUpdate/0
""",
        "TooltipDock.m": """
TheBazaar.UI.Tooltips.MobileTooltipPositioningStrategy PositionTooltip/4 LatePositionAdjust/1
TheBazaar.UI.Tooltips.MobileTooltipLifecyclePolicy OnShow/1 OnFadeOut/1
TheBazaar.UI.Tooltips.CardTooltipController StartTooltipFadeOut/0 OnFadeOutComplete/0
?TheBazaar.UI.Tooltips.MobileTooltipFadeAnimator GetShowXPosition/2
?UnityEngine.UI.ScrollRect
?UnityEngine.Input GetMouseButton/1
""",
        "TooltipExtras.m": """
?BazaarGameShared.Domain.Tooltips.ETooltipType
?BazaarGameShared.Domain.Effect.TCardAbility
?TheBazaar.CardQuestEntryData
?TheBazaar.CardQuestGroupData
?TheBazaar.UI.Tooltips.TooltipQuestEntry
?TheBazaar.UI.Tooltips.TooltipQuestGroup
?TheBazaar.UI.Tooltips.CardTooltipController _questGroups _questData
?TheBazaar.Tooltips.CardTooltipData RenderQuestTooltips/2
""",
        "CatalogArtwork.m": """
?UnityEngine.Texture get_width/0 get_height/0
?UnityEngine.TextureFormat
?UnityEngine.Vector2
?UnityEngine.AddressableAssets.Addressables LoadResourceLocationsAsync/2 get_ResourceManager/0
?UnityEngine.RenderTexture get_active/0 set_active/1 ReleaseTemporary/1 GetTemporary/3
?UnityEngine.Graphics Blit/4 Blit/2
?UnityEngine.Texture2D .ctor/4 ReadPixels/4
?UnityEngine.Material GetTexture/1
?UnityEngine.ImageConversion EncodeToPNG/1
?UnityEngine.Object Destroy/1
?TheBazaar.GameInstance get_Instance/0
?TheBazaar.Assets.Scripts.ScriptableObjectsScripts.CardAssetDataSO cardMaterialReference
""",
    },
    "HistoryAndReplay": {
        "History.m": """
TheBazaar.AppState _cachedRunInitialized get_IsSyncingRun/0
TheBazaar.Data get_SimPvpOpponent/0 ?get_SelectedPlayMode/0
?TheBazaar.ClientCache Profile
?BazaarGameClient.Domain.Models.Run get_Day/0 get_Hour/0 get_Victories/0 get_Losses/0 get_Opponent/0 get_PlayMode/0
?BazaarGameShared.Infra.Messages.GameSimEvents.SimPvpOpponent
?TheBazaar.StartTournamentSpectateAppState
?Bazaar.Hero
?Bazaar.Rank
?Bazaar.ServerEnvironment
?TheBazaar.Auth.AccountSessionCoordinator _sdk get_RatingRanking/0
?Bazaar.BazaarSdk GetHeroRanking/1
?Networking.TournamentSpectatorService get_IsSpectating/0
""",
        "HistoryValues.m": """
?TheBazaar.PlayerProfile Username
?BazaarGameShared.Domain.Core.InstanceId
?BazaarGameShared.TempoNet.Enums.ERank
?BazaarGameShared.TempoNet.Models.BazaarCollectionLoadout
?BazaarGameShared.TempoNet.Models.BazaarHeroLoadout
?BazaarGameShared.TempoNet.Models.PlayerRankResponse <Rank>k__BackingField <Division>k__BackingField <Rating>k__BackingField <SeasonID>k__BackingField
?BazaarGameShared.TempoNet.Models.PlayerProfileResponse <Username>k__BackingField
""",
        "RunSkillImpact.m": """
?BazaarGameShared.Infra.Messages.NetMessageRunInitialized <RunId>k__BackingField
?Networking.NetworkManager GetInstance/0 _runId
?System.Collections.IEnumerable GetEnumerator/0
?System.Collections.IEnumerator MoveNext/0 get_Current/0
?System.IDisposable Dispose/0
""",
        "HistoryMenu.m": """
?System.Byte
?UnityEngine.Color
?UnityEngine.UI.ColorBlock get_normalColor/0 get_pressedColor/0 set_pressedColor/1
?UnityEngine.UI.Graphic
?UnityEngine.UI.LayoutGroup
?UnityEngine.UI.Shadow
?UnityEngine.UI.SpriteState get_pressedSprite/0
?TheBazaar.UI.Menu.SceneSelectOptionContainer _toggle _text _icon
?TheBazaar.UI.Menu.NavigationMenuController OnMenuSelected/0
?UnityEngine.Texture2D .ctor/2 Apply/2
?UnityEngine.ImageConversion LoadImage/2
?UnityEngine.Sprite Create/3
?UnityEngine.UI.Toggle SetIsOnWithoutNotify/1
?UnityEngine.UI.Selectable DoStateTransition/2
""",
        "NativeReplay.m": """
?TheBazaar.PVPCombatState
?TheBazaar.ReplayState <IsReplaying>k__BackingField _wasPVPCombat _sequence
?TheBazaar.CombatSequenceMessages SpawnMessage CombatMessage DespawnMessage
""",
        "NativeReplayCodec.m": """
?BazaarGameShared.Infra.Messages.CombatSimEvents.CombatSim
?System.IO.Stream
?System.RuntimeTypeHandle
?BoardManager _lastCombatSim
?Networking.NetworkManager GetInstance/0 _netMessageProcessor
?TheBazaar.NetMessageProcessor <LastCombatSequence>k__BackingField
?TheBazaar.CombatSequenceMessages .ctor/3
?System.RuntimeType get_TypeHandle/0
?System.Runtime.CompilerServices.RuntimeHelpers RunClassConstructor/1
?System.Threading.CancellationToken get_None/0
?System.IO.MemoryStream .ctor/1
?BazaarGameShared.MessagePackConfig Options
?MessagePack.MessagePackSerializerOptions
?MessagePack.MessagePackSerializer Serialize/4 Deserialize/4
?BazaarGameShared.Infra.Messages.NetMessageCombatSim
?BazaarGameShared.Infra.Messages.NetMessageGameSim
""",
        "NativeReplayPreflight.m": """
?SceneLoader|TheBazaar.SceneLoader IsSceneLoaded/1 get_ActiveScene/0 get_IsTransitioning/0
?TheBazaar.EmptyState
?TheBazaar.SceneID
?TheBazaar.ClientCache RunConfig
?TheBazaar.RunConfigurationCache
?TheBazaar.AppState _isInitialized get_IsWaitingForServerResponse/0
?TheBazaar.GameSimHandler <IsHandlingRunSync>k__BackingField
?TheBazaar.Data get_HasActiveRun/0
""",
        "NativeReplayEngine.m": """
?AnchorSide
?AnchorType
?EncounterController
?TheBazaar.SharedVariablesSO
?TheBazaar.UI.Components.BoardUIController
?TheBazaar.UI.Components.PrestigeBarController
?TheBazaar.UI.EncounterPicker.EncounterPickerMapController
?TheBazaar.InjectedEncounterPickerMapController
?TheBazaar.RecapReplayButtonController
?TheBazaar.BoardButtonsManager
?BazaarGameShared.Infra.Messages.GameSimEvents.GameSimEventCardSpawned
?BazaarGameShared.Infra.Messages.GameSimEvents.GameSimEventPlayerInitialized
?BazaarGameShared.Infra.Messages.GameSimEvents.GameSimEventPlayerSkillEquipped
?BazaarGameShared.Infra.Messages.GameSimEvents.GameSimEventSocketsUnlocked
?TheBazaar.AppState TryPushState/0 _messageProcessor _sharedVariablesSo _gameSimHandler Reset/0
?TheBazaar.ReplayState Replay/0
TheBazaar.Data ResetRunData/0 get_SimPvpOpponent/0 set_SimPvpOpponent/1 ?MenuSelection ?ApplySimPvpOpponent/1 ?GetOrCreateCard/3 ?RegisterPlayerHealthBar/1
?TheBazaar.MenuSelection get_Hero/0 SetHero/2
BazaarGameClient.Domain.Models.Run get_Player/0
BazaarGameClient.Domain.Models.Player get_Hero/0 set_Hero/1
BazaarGameShared.Domain.Core.Types.EHero Common Hero8|TheDragons
BazaarGameShared.Domain.Core.Types.ETier Bronze
BazaarGameShared.Infra.Messages.GameSimEvents.GameSim CurrentState
BazaarGameShared.Infra.Messages.GameSimEvents.SimUpdateRunState PvpOpponent
BazaarGameShared.Infra.Messages.GameSimEvents.SimPvpOpponent get_Hero/0 get_Name/0 get_Rank/0 get_PlayerLoadout/0 ?set_Hero/1 ?set_Name/1 ?set_Rank/1 ?set_PlayerLoadout/1
?BazaarGameShared.TempoNet.Models.BazaarCollectionLoadout .ctor/0 heroSkinIds cardSkinIds accountId
?System.Reflection.MethodBase Invoke/2
?TheBazaar.DataExtensions TryAddToContainer/2 Update/3
?TheBazaar.Events LoadingScreenFadeOut RunInterrupted TryShowEmptyOpponentHealthBar TryRefillOpponentHealthBar
?TheBazaar.GameInstance _sharedVariablesSo
?TheBazaar.NetMessageProcessor set_LastCombatSequence/1 get_LastCombatSequence/0 Handle/1 CombatSequenceCreated
?TheBazaar.GameSimHandler ProcessEvents/1 ProcessCardSpawnedEvents/3
?TheBazaar.SkillPresentationManager Initialize/1
TheBazaar.CollectionManager GetEquippedHeroSkin/1 ?GetEquippedHeroSkin/2 ?UnregisterOpponentCollectibles/0
?RunManager _baseBoardReference BoardBuilder ReturnToMainMenu/0
?BoardBuilder .ctor/0 SetUpBoard/1 LoadHeroPortraitAsync/4
?BoardManager GetAnchor/2 RefreshPlayerPortraitAsync/1
?GameServiceManager Init/1
?SceneLoader LoadScene/6 LoadSceneAdditive/2 SetActiveScene/2 LoadingComplete/0 UnloadScene/2
?UnityEngine.Object FindObjectsByType/3
?System.Enum GetValues/1
""",
        "EndOfRunScreenshot.m": """
?TheBazaar.UI.EndOfRun.EndOfRunScreenController _activeController _transitionCount
?TheBazaar.UI.EndOfRun.EndOfRunSummaryController _skillSequence get_BuildRevealed/0
?UnityEngine.Application get_persistentDataPath/0
?UnityEngine.ScreenCapture CaptureScreenshot/1
""",
    },
    "CollectionAndRank": {
        "CollectionFilter.m": """
?TheBazaar.UI.CollectionUIController collectionsController _allItems _refreshVersion _heroFilterRect rightAnchor heroFilter heroFilterCount _currentCollectionIndex collectionIcons _isLoading _changingCollection get_FilterHero/0 GetFirstActiveCollectionIndex/0 UpdateCollectionTabButtons/1 UpdateCollection/1
?TheBazaar.UI.CollectionsScreenController shelfSaleItems HasCollection/1 SetupShelfData/1
?TheBazaar.CollectionManager FitsHero/2
?BazaarSaleItem Cost CollectionType
?System.Array GetValue/1
""",
        "RankDisplay.m": """
?AssetScope
?Bazaar.HeroRanking
?Bazaar.Ranking
?TheBazaar.HeroBannerController _leaderboardPositionLabel _rankDivisionLabel _rankBadgeSO
?TheBazaar.HeroManager GetHeroMetalImage/2
?TheBazaar.RankBadgeSO GetRankBadge/1
?AssetLoader LoadSpriteAsyncByReference/2
?TheBazaar.UI.EndOfRun.EndOfRunRankController currentLeaderboardPosition currentRank currentRankDivision postRunLeaderboardPosition postRunRank postRunRankDivision
?TheBazaar.UI.MainMenu.MainMenuBaseView _heroBanner
""",
    },
    "PowerAndAudio": {
        "DisplayTuning.m": """
?PlayerPreferences get_Data/0
?PreferencesData get_TargetFramerate/0 get_VideoSynchronization/0
?UnityEngine.Application get_targetFrameRate/0 set_targetFrameRate/1
?UnityEngine.Screen get_currentResolution/0
?UnityEngine.Resolution m_RefreshRate
?UnityEngine.RefreshRate numerator denominator
?UnityEngine.Rendering.GraphicsSettings get_currentRenderPipeline/0
?UnityEngine.Rendering.Universal.UniversalRenderPipelineAsset get_renderScale/0 set_renderScale/1 get_msaaSampleCount/0 set_msaaSampleCount/1
?UnityEngine.QualitySettings get_antiAliasing/0 set_antiAliasing/1
?UnityEngine.Rendering.OnDemandRendering get_renderFrameInterval/0 set_renderFrameInterval/1
?TheBazaar.QualityFramework.PerformanceController _isInitialized ApplySettings/0 _adaptivePerformanceIsActive _currentQualitySetting _targetFrameTimeing
?TheBazaar.QualityFramework.QualitySettingsSO+QualitySettings DynamicFrameCapping
""",
        "AudioBankSupervisor.m": """
?SoundManager _voBankLru Banks TutorialBank TutorialAssetBank VOPlayer _quitting _inFlightBankLoads _inFlightVOBankLoads PlayingSoundTrackSO _boardAudioBank MasterBank MasterAssetBank MasterStringsBank CommonBank CommonAssetBank IsBankLoaded/2 UnloadRegisteredBank/2 UnloadBank/2
?VOBankLru _capacity _nodes _order
?VOPlayer IsTutorialVOPlaying/0
?Assets.Scripts.Audio.FModBank get_Type/0
""",
    },
}



# History.m returns early when the SDK provides a result. Older clients
# instead expose ClientCache.Rank or DataProvider. Each path is conjunctive.
HISTORY_PATHS = {
    "rank": (("TheBazaar.Auth.AccountSessionCoordinator::get_RankStanding/0",),
             ("TheBazaar.ClientCache::Rank",)),
    "channel": (("TheBazaar.Config::GetSdkEnvironment/0",),
                ("Core.Data.Providers.DataProvider::GetClientFlavor/0",)),
    "auth": (("TheBazaar.Auth.AccountSessionCoordinator::get_AccessToken/0",),
             ("TheBazaar.GameInstance::get_Instance/0",
              "TheBazaar.GameInstance::get_AccessTokenProvider/0|get__accessTokenProvider/0|_accessTokenProvider|<AccessTokenProvider>k__BackingField",
              "Core.Data.Providers.DataProvider::GetPlatform/0",
              "Core.Data.Providers.DataProvider::GetClientFlavor/0")),
}


def present(index, spec):
    owner, members = spec.split("::")
    return owner in index and bool(index[owner][0].intersection(members.split("|")))


def check(path, strict=False):
    target = {"path": str(path)}
    report = {"target": target, "modules": {}, "checks": [], "fingerprints": {}}

    def record(group, source, requirement, optional, match):
        status = "PASS" if match else ("WARN" if optional else "FAIL")
        report["checks"].append(dict(module=group, source=source, item=requirement,
                                     level="optional" if optional else "required",
                                     status=status, match=match))
        counts = report["modules"].setdefault(group, dict(PASS=0, WARN=0, FAIL=0))
        counts[status] += 1

    try:
        binary, dat = inputs(Path(path), target)
        exports, data, sections = macho(binary, target)
        report["sections"] = {name: {} for name in sections}
        for name in [*BINDINGS, *GUARDED]:
            symbol = "il2cpp_" + name
            record("RuntimeCore", GUARDED.get(name, "UnityRuntime.h, UnityRuntime.m"),
                   symbol, name in GUARDED, symbol if symbol in exports else None)
        for label, (source, words) in PATTERNS.items():
            sequence = struct.pack(f"<{len(words)}I", *words)
            hits = 0
            for section, (start, end) in sections.items():
                count = 0
                pos = start
                while (pos := data.find(sequence, pos, end)) != -1:
                    count += pos % 4 == 0
                    pos += 4 - pos % 4
                report["sections"][section][label] = count
                hits += count
            report["fingerprints"][label] = hits
            record("ARM64", source, label, False, hits)
        if any(report["fingerprints"].values()):
            report["note"] = CAVEAT
        index = metadata(dat, target)
        for module, sources in CONTRACTS.items():
            for source, rows in sources.items():
                for row in rows.strip().splitlines():
                    owner, *members = row.split()
                    optional = owner.startswith("?")
                    owner = owner.lstrip("?")
                    resolved = next((n for n in owner.split("|") if n in index), None)
                    record(module, source, owner, optional, resolved)
                    if not resolved:
                        continue
                    # FindClass returns the first match, never merge assemblies.
                    available = index[resolved][0]
                    for spec in members:
                        item = spec.lstrip("?")
                        found = next((x for x in item.split("|") if x in available), None)
                        record(module, source, resolved + "::" + item,
                               optional or spec.startswith("?"), found)
        for label, paths in HISTORY_PATHS.items():
            choices = [" & ".join(path) for path in paths]
            match = next((choice for choice, path in zip(choices, paths)
                          if all(present(index, spec) for spec in path)), None)
            record("HistoryAndReplay", "History.m", label + " " + " OR ".join(choices), True, match)
    except (ValueError, OSError, struct.error, EOFError, RuntimeError, zipfile.BadZipFile,
            plistlib.InvalidFileException, ExpatError, zlib.error) as exc:
        report["error"] = str(exc) or type(exc).__name__
    failed = "error" in report or any(c["FAIL"] for c in report["modules"].values())
    warned = any(c["WARN"] for c in report["modules"].values())
    report["exitCode"] = 1 if failed or (warned and strict) else 2 if warned else 0
    return report


def summary(report):
    target = report["target"]
    print(target["path"])
    print(" ".join(f"{key}={value}" for key, value in target.items()
                   if key not in ("path", "archive_notice")))
    if "archive_notice" in target:
        print(target["archive_notice"])
    for name, counts in report["modules"].items():
        print(f"{name:26} PASS {counts['PASS']} WARN {counts['WARN']} FAIL {counts['FAIL']}")
    for item in report["checks"]:
        if item["status"] != "PASS":
            print(f"{item['status']} {item['level']} {item['item']} ({item['source']})")
    if report["fingerprints"]:
        print(" ".join(f"{k}={v}" for k, v in report["fingerprints"].items()), report.get("note", ""))
    if "error" in report:
        print("FAIL", report["error"])
    print("exitCode =", report["exitCode"])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--json", nargs="?", const="-", metavar="OUT")
    parser.add_argument("--strict-optional", action="store_true")
    args = parser.parse_args(argv)
    report = check(args.path, args.strict_optional)
    if not args.json:
        summary(report)
    if args.json:
        output = json.dumps(report, ensure_ascii=False, indent=2)
        if args.json == "-":
            print(output)
        else:
            try:
                out = Path(args.json)
                if out.resolve() == args.path.resolve() or out.name in ("UnityFramework", "global-metadata.dat", "Info.plist"):
                    raise ValueError("禁止覆盖输入文件")
                out.write_text(output + "\n", encoding="utf-8")
                summary(report)
            except (ValueError, OSError) as exc:
                print(f"JSON 写入失败 {exc}", file=sys.stderr)
                return 1
    return report["exitCode"]


if __name__ == "__main__":
    sys.exit(main())
