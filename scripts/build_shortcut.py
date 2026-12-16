"""Generate an unsigned 更新BPP shortcut. See docs/iOS打包流程.md for format sources."""
import argparse
import plistlib
import re
from contextlib import contextmanager
from pathlib import Path
from uuid import uuid4

DEFAULT_REPO = "thunderning/bpp-ios-private-transfer"
DEFAULT_OUTPUT = Path("out/ota/更新BPP.unsigned.shortcut")
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?"
BUILD = rf"\Abpp-ios-({VERSION})(?:-[0-9a-f]{{9}}){{3}}\z"
FIELDS = ("assetUrl", "mode", "assetName", "assetSha256", "build", "notes")
DYLIB = "BazaarPlusPlus.dylib"
BUNDLE = "BPPCatalog.bundle"
EQUAL, DIFFERENT, PRESENT, EMPTY = 4, 5, 100, 101


def uid():
    return str(uuid4()).upper()


def attachment(**reference):
    return dict(WFSerializationType="WFTextTokenAttachment", Value=reference)


def variable(name):
    return attachment(Type="Variable", VariableName=name)


def text(*parts):
    """Inline magic variables use NSRange offsets in UTF-16 code units."""
    value = ""
    refs = {}
    for part in parts:
        if isinstance(part, str):
            value += part
        else:
            offset = len(value.encode("utf-16-le")) // 2
            refs[f"{{{offset}, 1}}"] = part["Value"]
            value += "\ufffc"
    return dict(WFSerializationType="WFTextTokenString",
                Value=dict(string=value, attachmentsByRange=refs))


def headers(pat, accept):
    fields = {"Authorization": text("Bearer ", pat), "Accept": text(accept),
              "X-GitHub-Api-Version": text("2022-11-28")}
    items = [dict(WFItemType=0, WFKey=text(k), WFValue=v) for k, v in fields.items()]
    return dict(WFSerializationType="WFDictionaryFieldValue",
                Value=dict(WFDictionaryFieldValueItems=items))


class Workflow:
    def __init__(self):
        self.actions = []

    def add(self, action, output=None, **params):
        if output:
            params.update(UUID=uid(), CustomOutputName=output)
        self.actions.append(dict(WFWorkflowActionIdentifier="is.workflow.actions." + action,
                                 WFWorkflowActionParameters=params))
        if output:
            return attachment(Type="ActionOutput", OutputUUID=params["UUID"], OutputName=output)

    @contextmanager
    def block(self, action, **params):
        group = uid()
        self.add(action, GroupingIdentifier=group, WFControlFlowMode=0, **params)
        yield group
        self.add(action, GroupingIdentifier=group, WFControlFlowMode=2, UUID=uid())

    def when(self, ref, condition, value=None, *, numeric=False):
        params = dict(WFInput=dict(Type="Variable", Variable=ref), WFCondition=condition)
        if numeric:
            params["WFNumberValue"] = value
        elif value is not None:
            params["WFConditionalActionString"] = text(value)
        return self.block("conditional", **params)

    def otherwise(self, group):
        self.add("conditional", GroupingIdentifier=group, WFControlFlowMode=1)

    def alert(self, *parts, confirm=False):
        self.add("alert", WFAlertActionTitle="更新BPP", WFAlertActionMessage=text(*parts),
                 WFAlertActionCancelButtonShown=confirm)

    def stop(self, message):
        self.alert(message)
        self.add("exit")

    def count(self, ref):
        return self.add("count", "项目数", Input=ref, WFCountType="Items")

    def one(self, ref, error):
        with self.when(self.count(ref), DIFFERENT, 1, numeric=True):
            self.stop(error)

    def match(self, ref, pattern, error):
        matches = self.add("text.match", "匹配结果", text=text(ref),
                           WFMatchTextPattern=pattern, WFMatchTextCaseSensitive=True)
        self.one(matches, error)
        return matches

    def group(self, matches, name):
        return self.add("text.match.getgroup", name, matches=matches,
                        WFGetGroupType="Group At Index", WFGroupIndex=1)

    def field(self, data, key):
        return self.add("getvalueforkey", key, WFInput=data, WFDictionaryKey=key,
                        WFGetDictionaryValueType="Value")

    def keys(self, data):
        return self.add("getvalueforkey", "所有键", WFInput=data, WFGetDictionaryValueType="All Keys")

    def hash(self, file):
        return self.add("hash", "SHA256", WFInput=file, WFHashType="SHA256")

    def lowercase(self, ref):
        return self.add("text.changecase", "小写摘要", text=text(ref), WFCaseType="lowercase")

    def path(self, file):
        return self.add("properties.files", "文件路径", WFFolder=file, WFContentItemPropertyName="File Path")

    def leaf(self, file):
        # Use File Path to retain extensions even when Files hides them.
        matches = self.match(self.path(file), r"(?:\A|/)([^/\r\n]+)/?\z", "无法确定文件名，请改用 USB")
        return self.group(matches, "完整文件名")

    def append(self, name, ref):
        self.add("appendvariable", WFVariableName=name, WFInput=ref)

    def folder(self, ref):
        return self.add("file.getfoldercontents", "文件夹内容", WFFolder=ref, Recursive=True)

    def expand(self, archive):
        extracted = self.add("unzip", "解压结果", WFArchive=archive)
        item = variable("Repeat Item")
        # Extract Archive can return a single enclosing folder, a mixed list,
        # or individual files. publish_ota only puts one directory in a patch.
        with self.when(self.count(extracted), EQUAL, 1, numeric=True) as single:
            self.append("补丁文件", self.folder(extracted))
            self.otherwise(single)
            with self.block("repeat.each", WFInput=extracted):
                with self.when(self.leaf(item), EQUAL, BUNDLE) as folder:
                    self.append("补丁文件", self.folder(item))
                    self.otherwise(folder)
                    self.append("补丁文件", item)
        return variable("补丁文件")

    def preflight(self, files, build):
        item = variable("Repeat Item")
        error = "补丁不完整、重复或无法展开 bundle，请改用完整包"
        with self.block("repeat.each", WFInput=files):
            name = self.leaf(item)
            with self.when(name, EQUAL, "patch.json") as manifest:
                self.append("补丁清单", item)
                self.otherwise(manifest)
                with self.when(name, EQUAL, DYLIB) as root:
                    self.append("相对路径", name)
                    self.otherwise(root)
                    with self.when(name, EQUAL, "plugin.json") as plugin:
                        self.append("相对路径", name)
                        self.otherwise(plugin)
                        key = self.add("gettext", "资源路径", WFTextActionText=text(BUNDLE + "/", name))
                        self.append("相对路径", key)
                        self.append("待写资源", name)

        self.one(variable("补丁清单"), error)
        patch = self.add("detect.dictionary", "补丁字典", WFInput=variable("补丁清单"))
        with self.when(self.field(patch, "build"), DIFFERENT, build):
            self.stop("补丁版本与 latest.json 不一致")
        keys = self.keys(self.field(patch, "files"))
        paths = variable("相对路径")
        with self.when(self.count(paths), DIFFERENT, self.count(keys), numeric=True):
            self.stop(error)
        joined = self.add("text.combine", "路径列表", text=paths, WFTextSeparator="New Lines")
        for path in (DYLIB, "plugin.json", BUNDLE + "/build.json", BUNDLE + "/panel-inputs.json"):
            self.match(joined, rf"(?m)^\Q{path}\E$", error)
        # Check literal keys, including dots, without Dictionary's key-path lookup.
        with self.block("repeat.each", WFInput=keys):
            self.match(item, r"\A(?:BazaarPlusPlus\.dylib|plugin\.json|BPPCatalog\.bundle/[A-Za-z0-9_.-]+)\z", error)
            self.match(joined, text(r"(?m)^\Q", item, r"\E$"), error)

    def save(self, file, subdir):
        directory = "LiveContainer/Tweaks/bazaar" + subdir
        self.add("comment", WFCommentActionText=(
            f"请点下方「存储文件」的文件夹，选「我的 iPhone/{directory}」。"
            "关闭「询问存储位置」，开启「覆盖现有文件」。"))
        saved = self.add("documentpicker.save", "存储结果", WFInput=file,
                         WFAskWhereToSave=False, WFSaveFileOverwrite=True)
        self.one(saved, "未存储文件，停止更新")
        # App container paths may have a UUID instead of the app's display name.
        self.match(self.path(saved), text(r"\Q/Tweaks/bazaar", subdir, "/", self.leaf(file), r"\E\z"),
                   "保存路径异常，请检查目录并恢复备份")
        with self.when(self.hash(saved), DIFFERENT, self.hash(file)):
            self.stop("保存结果不一致，请恢复备份")
        self.append("已写资源" if subdir else "已写插件", saved)

    def install(self, archive, build):
        files = self.expand(archive)
        self.preflight(files, build)
        item = variable("Repeat Item")
        with self.block("repeat.each", WFInput=files):
            name = self.leaf(item)
            with self.when(name, DIFFERENT, "patch.json"):
                with self.when(name, DIFFERENT, "plugin.json"):
                    with self.when(name, EQUAL, DYLIB) as dylib:
                        self.save(item, "")
                        self.otherwise(dylib)
                        self.save(item, "/" + BUNDLE)
        self.one(variable("已写插件"), "插件写入数量异常，请恢复备份")
        with self.when(self.count(variable("已写资源")), DIFFERENT,
                       self.count(variable("待写资源")), numeric=True):
            self.stop("资源写入数量异常，请恢复备份")
        self.alert("补丁已保存 ", build, "\n请核对两处文件并重启 LiveContainer 和游戏。")


def build_shortcut(repo=DEFAULT_REPO):
    if (not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+", repo)
            or repo.split("/")[1] in (".", "..")):
        raise ValueError("Expected GitHub owner/repository")
    api = f"https://api.github.com/repos/{repo}/"
    prefix = api + "releases/assets/"
    pattern = r"\Ahttps://api\.github\.com/repos/" + re.escape(repo) + r"/releases/assets/([0-9]+)\z"
    wf = Workflow()
    pat = wf.add("gettext", "只读 PAT", WFTextActionText="")
    with wf.when(pat, EMPTY):
        wf.stop("请先在第一个文本动作填写单仓只读 PAT")
    invalid = wf.add("text.match", "非法字符", text=text(pat), WFMatchTextPattern=r"[^A-Za-z0-9_]",
                     WFMatchTextCaseSensitive=True)
    with wf.when(invalid, PRESENT):
        wf.stop("请检查令牌是否包含空格、换行或非法字符")
    incoming = attachment(Type="ExtensionInput")
    with wf.when(incoming, PRESENT):
        wf.one(incoming, "只能传入一个通知地址")
        wf.match(incoming, pattern, "通知地址无效，已拒绝请求")

    latest = wf.add("downloadurl", "latest.json", WFURL=api + "contents/latest.json",
                    WFHTTPMethod="GET", ShowHeaders=True, WFHTTPHeaders=headers(pat, "application/vnd.github.raw+json"))
    data = wf.add("detect.dictionary", "发布清单", WFInput=latest)
    url, mode, name, digest, build, notes = (wf.field(data, key) for key in FIELDS)
    with wf.when(incoming, PRESENT):
        with wf.when(incoming, DIFFERENT, url):
            wf.stop("旧通知，请手动更新")
    asset_id = wf.group(wf.match(url, pattern, "资产地址无效"), "资产 ID")
    wf.match(asset_id, r"\A[1-9][0-9]*\z", "资产 ID 无效")
    wf.match(mode, r"\A(?:patch|full)\z", "未知更新模式")
    wf.match(digest, r"\A[0-9a-fA-F]{64}\z", "清单 SHA-256 无效")
    version = wf.group(wf.match(build, BUILD, "构建标记无效"), "版本")
    with wf.when(mode, EQUAL, "full") as full:
        expected = wf.add("gettext", "完整包名", WFTextActionText=text("BazaarPlusPlus-iOS-v", version, "-plugin.zip"))
        with wf.when(name, DIFFERENT, expected):
            wf.stop("完整包名不符")
        wf.otherwise(full)
        expected = wf.add("gettext", "补丁包名", WFTextActionText=text("BazaarPlusPlus-iOS-v", version, "-patch.zip"))
        with wf.when(name, DIFFERENT, expected):
            wf.stop("补丁包名不符")
    # notes may be the empty string. Require the key and string type nonetheless.
    raw = wf.add("detect.text", "清单文本", WFInput=latest)
    for key in FIELDS:
        wf.match(raw, rf'[\x7b,]\s*"{key}"\s*:\s*"', f"清单 {key} 缺失或类型错误")
    wf.alert("构建 ", build, "\n模式 ", mode, "\n说明 ", notes,
             "\n请先退出游戏和 LiveContainer，确认已备份且基线正确再继续。", confirm=True)
    binary = wf.add("downloadurl", "下载文件", WFURL=text(prefix, asset_id),
                    WFHTTPMethod="GET", ShowHeaders=True, WFHTTPHeaders=headers(pat, "application/octet-stream"))
    archive = wf.add("setitemname", "BPP.zip", WFInput=binary, WFName="BPP.zip", WFDontIncludeFileExtension=False)
    with wf.when(wf.lowercase(wf.hash(archive)), DIFFERENT, wf.lowercase(digest)):
        wf.stop("SHA-256 校验失败，未安装")
    with wf.when(mode, EQUAL, "full"):
        saved = wf.add("documentpicker.save", "暂存 ZIP", WFInput=archive,
                       WFAskWhereToSave=True, WFSaveFileOverwrite=False)
        wf.one(saved, "完整包未保存")
        wf.alert("请在「文件」App 手动解压 BPP.zip，移走旧两件，替换 BazaarPlusPlus.dylib 和整个 BPPCatalog.bundle。")
        wf.add("exit")
    wf.install(archive, build)
    question = dict(Category="Parameter", ActionIndex=0, ParameterKey="WFTextActionText",
                    Text=f"粘贴仅限 {repo} 的 Contents 只读 PAT（请勿分享）", DefaultValue="")
    return dict(WFWorkflowClientVersion="2106.0.3", WFWorkflowMinimumClientVersion=900,
                WFWorkflowMinimumClientVersionString="900", WFWorkflowImportQuestions=[question],
                WFWorkflowIcon=dict(WFWorkflowIconGlyphNumber=61440, WFWorkflowIconStartColor=3031607807),
                WFWorkflowInputContentItemClasses=["WFStringContentItem"], WFWorkflowOutputContentItemClasses=[],
                WFWorkflowHasShortcutInputVariables=True, WFWorkflowNoInputBehavior={},
                WFWorkflowTypes=[], WFQuickActionSurfaces=[], WFWorkflowActions=wf.actions)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--repo", default=DEFAULT_REPO)
    args = parser.parse_args(argv)
    try:
        workflow = build_shortcut(args.repo)
    except ValueError as exc:
        parser.error(str(exc))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))


if __name__ == "__main__":
    main()
