"""Graphical IPA injector for the standalone BazaarPlusPlus iOS plugin package."""

import argparse
import ctypes
import os
import subprocess
import sys
import threading
import tkinter as tk
import webbrowser
from pathlib import Path
from tkinter import filedialog, messagebox, ttk

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import inject_ipa  # noqa: E402


def enable_high_dpi():
    if sys.platform == "win32":
        try:
            ctypes.windll.shcore.SetProcessDpiAwareness(1)
        except Exception:
            try:
                ctypes.windll.user32.SetProcessDPIAware()
            except Exception:
                pass


def format_bytes(size):
    for unit in ("B", "KB", "MB", "GB"):
        if size < 1024 or unit == "GB":
            return f"{size:.2f} {unit}" if unit in ("MB", "GB") else f"{size} {unit}"
        size /= 1024.0
    return f"{size:.2f} GB"


def reveal_in_file_manager(target_path):
    target = Path(target_path).resolve()
    if sys.platform == "win32":
        if target.is_file():
            subprocess.Popen(["explorer", "/select,", str(target)])
        else:
            os.startfile(str(target.parent))
    elif sys.platform == "darwin":
        if target.is_file():
            subprocess.Popen(["open", "-R", str(target)])
        else:
            subprocess.Popen(["open", str(target.parent)])
    else:
        webbrowser.open(target.parent.as_uri())


class InjectorApp:
    def __init__(self, root, initial_ipa=None, initial_plugin=None):
        self.root = root
        self.running = False
        self._closed = False
        self._custom_output = False
        self.last_output_path = None

        self.root.title("BazaarPlusPlus iOS 插件注入工具")
        self.root.minsize(640, 440)
        self.root.resizable(True, False)
        self.root.protocol("WM_DELETE_WINDOW", self._on_close)

        self.stock_var = tk.StringVar()
        self.output_var = tk.StringVar()
        self.plugin_var = tk.StringVar()
        self.plugin_badge_var = tk.StringVar()
        self.overwrite_var = tk.BooleanVar(value=True)
        self.progress_var = tk.DoubleVar(value=0.0)
        self.status_var = tk.StringVar(value="请选择干净的原版脱壳 .ipa 文件，然后点击「开始注入」。")

        self._build_ui()

        detected_plugin = initial_plugin or inject_ipa.resolve_default_plugin()
        if detected_plugin is not None:
            self._set_plugin(Path(detected_plugin))
        else:
            self._refresh_plugin_badge()

        if initial_ipa:
            self._set_stock_ipa(Path(initial_ipa))

        self.root.update_idletasks()
        self._center_window()

    def _center_window(self):
        w = max(self.root.winfo_width(), 660)
        h = self.root.winfo_reqheight()
        sw = self.root.winfo_screenwidth()
        sh = self.root.winfo_screenheight()
        x = max((sw - w) // 2, 0)
        y = max((sh - h) // 3, 0)
        self.root.geometry(f"{w}x{h}+{x}+{y}")

    def _build_ui(self):
        style = ttk.Style(self.root)
        if "vista" in style.theme_names():
            style.theme_use("vista")
        elif "clam" in style.theme_names():
            style.theme_use("clam")

        container = ttk.Frame(self.root, padding=16)
        container.pack(fill="both", expand=True)
        container.columnconfigure(1, weight=1)

        header = ttk.Frame(container)
        header.grid(row=0, column=0, columnspan=3, sticky="ew", pady=(0, 12))
        header.columnconfigure(0, weight=1)

        title_lbl = ttk.Label(
            header,
            text="BazaarPlusPlus iOS 插件注入工具",
            font=("Microsoft YaHei UI", 14, "bold") if sys.platform == "win32" else ("", 14, "bold"),
        )
        title_lbl.grid(row=0, column=0, sticky="w")

        self.plugin_badge_lbl = ttk.Label(header, textvariable=self.plugin_badge_var)
        self.plugin_badge_lbl.grid(row=0, column=1, sticky="e")

        ttk.Label(container, text="原版脱壳 IPA：").grid(row=1, column=0, sticky="w", pady=6)
        self.stock_entry = ttk.Entry(container, textvariable=self.stock_var)
        self.stock_entry.grid(row=1, column=1, sticky="ew", padx=(6, 8), pady=6)
        self.stock_btn = ttk.Button(container, text="选择 IPA...", command=self._choose_stock_ipa, width=12)
        self.stock_btn.grid(row=1, column=2, sticky="e", pady=6)

        ttk.Label(container, text="输出 IPA 路径：").grid(row=2, column=0, sticky="w", pady=6)
        self.output_entry = ttk.Entry(container, textvariable=self.output_var)
        self.output_entry.grid(row=2, column=1, sticky="ew", padx=(6, 8), pady=6)
        self.output_btn = ttk.Button(container, text="另存为...", command=self._choose_output_ipa, width=12)
        self.output_btn.grid(row=2, column=2, sticky="e", pady=6)

        self.overwrite_chk = ttk.Checkbutton(
            container,
            text="若输出文件已存在则直接覆盖",
            variable=self.overwrite_var,
        )
        self.overwrite_chk.grid(row=3, column=1, columnspan=2, sticky="w", padx=(6, 0), pady=(0, 6))

        ttk.Label(container, text="插件包来源：").grid(row=4, column=0, sticky="w", pady=6)
        self.plugin_entry = ttk.Entry(container, textvariable=self.plugin_var, state="readonly")
        self.plugin_entry.grid(row=4, column=1, sticky="ew", padx=(6, 8), pady=6)
        self.plugin_btn = ttk.Button(container, text="更换插件...", command=self._open_plugin_menu, width=12)
        self.plugin_btn.grid(row=4, column=2, sticky="e", pady=6)

        self.plugin_menu = tk.Menu(self.root, tearoff=0)
        self.plugin_menu.add_command(label="选择插件压缩包 (.zip)...", command=self._choose_plugin_zip)
        self.plugin_menu.add_command(label="选择已解压插件文件夹...", command=self._choose_plugin_dir)

        action_row = ttk.Frame(container)
        action_row.grid(row=5, column=0, columnspan=3, sticky="ew", pady=(12, 10))
        action_row.columnconfigure(0, weight=1)

        self.start_btn = ttk.Button(action_row, text="开始注入", command=self._start_injection)
        self.start_btn.grid(row=0, column=0, sticky="ew", padx=(0, 8))

        self.reveal_btn = ttk.Button(
            action_row,
            text="打开所在文件夹",
            command=self._reveal_output,
            state="disabled",
            width=16,
        )
        self.reveal_btn.grid(row=0, column=1, sticky="e")

        self.progress_bar = ttk.Progressbar(
            container,
            mode="determinate",
            maximum=100.0,
            variable=self.progress_var,
        )
        self.progress_bar.grid(row=6, column=0, columnspan=3, sticky="ew", pady=(0, 4))

        self.status_lbl = ttk.Label(container, textvariable=self.status_var)
        self.status_lbl.grid(row=7, column=0, columnspan=3, sticky="w", pady=(0, 8))

        log_frame = ttk.LabelFrame(container, text="执行结果与日志", padding=6)
        log_frame.grid(row=8, column=0, columnspan=3, sticky="nsew")
        log_frame.columnconfigure(0, weight=1)
        log_frame.rowconfigure(0, weight=1)
        container.rowconfigure(8, weight=1)

        self.log_text = tk.Text(log_frame, height=7, wrap="word", state="disabled")
        self.log_text.grid(row=0, column=0, sticky="nsew")
        scroll = ttk.Scrollbar(log_frame, orient="vertical", command=self.log_text.yview)
        scroll.grid(row=0, column=1, sticky="ns")
        self.log_text.configure(yscrollcommand=scroll.set)

        self._set_log(
            "提示：\n"
            "1. 请使用从可靠途径获取的「干净脱壳版」The Bazaar .ipa。\n"
            "2. 注入后的 .ipa 需要使用 Sideloadly / SideStore / Feather / ESign 等工具签名安装。"
        )

    def _set_log(self, text):
        self.log_text.configure(state="normal")
        self.log_text.delete("1.0", "end")
        self.log_text.insert("1.0", text)
        self.log_text.configure(state="disabled")

    def _refresh_plugin_badge(self):
        plugin_raw = self.plugin_var.get().strip()
        if not plugin_raw:
            self.plugin_badge_var.set("插件状态：未选择")
            return
        try:
            meta = inject_ipa.read_plugin_meta(Path(plugin_raw))
            version = meta.get("version")
            if version:
                self.plugin_badge_var.set(f"插件就绪：v{version}")
            else:
                self.plugin_badge_var.set("插件就绪")
        except Exception:
            self.plugin_badge_var.set("插件读取异常")

    def _set_plugin(self, path):
        resolved = Path(path).resolve()
        self.plugin_var.set(str(resolved))
        self._refresh_plugin_badge()
        stock_raw = self.stock_var.get().strip()
        if stock_raw and not self._custom_output:
            try:
                self.output_var.set(str(inject_ipa.default_output_path(Path(stock_raw), resolved)))
            except Exception:
                pass

    def _set_stock_ipa(self, path):
        resolved = Path(path).resolve()
        self.stock_var.set(str(resolved))
        plugin_raw = self.plugin_var.get().strip()
        if plugin_raw:
            try:
                self.output_var.set(str(inject_ipa.default_output_path(resolved, Path(plugin_raw))))
            except Exception:
                self.output_var.set(str(resolved.with_name(f"{resolved.stem}-BPP.ipa")))
        else:
            self.output_var.set(str(resolved.with_name(f"{resolved.stem}-BPP.ipa")))
        self._custom_output = False

    def _choose_stock_ipa(self):
        initial_dir = None
        current = self.stock_var.get().strip()
        if current and Path(current).parent.exists():
            initial_dir = str(Path(current).parent)
        selected = filedialog.askopenfilename(
            parent=self.root,
            title="选择干净的原版脱壳 IPA",
            initialdir=initial_dir,
            filetypes=[("iOS 应用包 (*.ipa)", "*.ipa"), ("所有文件", "*.*")],
        )
        if selected:
            self._set_stock_ipa(Path(selected))

    def _choose_output_ipa(self):
        current = self.output_var.get().strip() or self.stock_var.get().strip()
        initial_dir = str(Path(current).parent) if current and Path(current).parent.exists() else None
        initial_file = Path(current).name if current else "TheBazaar-BPP.ipa"
        selected = filedialog.asksaveasfilename(
            parent=self.root,
            title="选择注入后 IPA 保存位置",
            initialdir=initial_dir,
            initialfile=initial_file,
            defaultextension=".ipa",
            filetypes=[("iOS 应用包 (*.ipa)", "*.ipa"), ("所有文件", "*.*")],
        )
        if selected:
            self.output_var.set(str(Path(selected).resolve()))
            self._custom_output = True

    def _open_plugin_menu(self):
        x = self.plugin_btn.winfo_rootx()
        y = self.plugin_btn.winfo_rooty() + self.plugin_btn.winfo_height()
        self.plugin_menu.tk_popup(x, y)

    def _choose_plugin_zip(self):
        selected = filedialog.askopenfilename(
            parent=self.root,
            title="选择 BazaarPlusPlus 插件压缩包 (.zip)",
            filetypes=[("插件压缩包 (*.zip)", "*.zip"), ("所有文件", "*.*")],
        )
        if selected:
            self._set_plugin(Path(selected))

    def _choose_plugin_dir(self):
        selected = filedialog.askdirectory(
            parent=self.root,
            title="选择已解压的 BazaarPlusPlus 插件文件夹",
        )
        if selected:
            self._set_plugin(Path(selected))

    def _set_controls_enabled(self, enabled):
        entry_state = "normal" if enabled else "disabled"
        btn_state = "normal" if enabled else "disabled"
        self.stock_entry.configure(state=entry_state)
        self.output_entry.configure(state=entry_state)
        self.stock_btn.configure(state=btn_state)
        self.output_btn.configure(state=btn_state)
        self.overwrite_chk.configure(state=btn_state)
        self.plugin_btn.configure(state=btn_state)
        self.start_btn.configure(state=btn_state)

    def _start_injection(self):
        if self.running:
            return
        stock_raw = self.stock_var.get().strip()
        output_raw = self.output_var.get().strip()
        plugin_raw = self.plugin_var.get().strip()

        if not stock_raw:
            messagebox.showwarning("缺少原版 IPA", "请先点击「选择 IPA...」选择原版脱壳 .ipa 文件。", parent=self.root)
            return
        stock_path = Path(stock_raw)
        if not stock_path.is_file():
            messagebox.showerror("文件不存在", f"找不到原版 IPA 文件：\n{stock_path}", parent=self.root)
            return
        if not plugin_raw:
            messagebox.showwarning("缺少插件包", "请点击「更换插件...」选择 BazaarPlusPlus 插件包。", parent=self.root)
            return
        plugin_path = Path(plugin_raw)
        if not plugin_path.exists():
            messagebox.showerror("插件不存在", f"找不到插件路径：\n{plugin_path}", parent=self.root)
            return

        output_path = Path(output_raw) if output_raw else inject_ipa.default_output_path(stock_path, plugin_path)
        overwrite = bool(self.overwrite_var.get())
        if output_path.exists() and not overwrite:
            messagebox.showwarning("文件已存在", f"输出文件已存在：\n{output_path}\n请勾选「覆盖已有文件」或更改保存路径。", parent=self.root)
            return

        self.running = True
        self.last_output_path = None
        self.reveal_btn.configure(state="disabled")
        self._set_controls_enabled(False)
        self.progress_var.set(1.0)
        self.status_var.set("1% · 准备开始注入...")
        self._set_log(
            f"输入 IPA：{stock_path}\n"
            f"插件来源：{plugin_path}\n"
            f"输出 IPA：{output_path}\n\n"
            "正在处理，2.8 GB 大包体通常需要 20–40 秒，请耐心等待..."
        )

        def worker():
            try:
                def on_progress(fraction, message):
                    if not self._closed:
                        self.root.after(0, self._on_progress, fraction, message)

                record = inject_ipa.inject_ipa(
                    stock_path,
                    plugin_path,
                    output_path,
                    overwrite=overwrite,
                    progress=on_progress,
                )
                if not self._closed:
                    self.root.after(0, self._on_success, record)
            except Exception as exc:
                if not self._closed:
                    self.root.after(0, self._on_error, str(exc))

        threading.Thread(target=worker, daemon=True).start()

    def _on_progress(self, fraction, message):
        if self._closed:
            return
        pct = int(round(fraction * 100))
        self.progress_var.set(fraction * 100.0)
        self.status_var.set(f"{pct}% · {message}")

    def _on_success(self, record):
        self.running = False
        self._set_controls_enabled(True)
        self.progress_var.set(100.0)
        self.status_var.set("100% · 注入成功并已通过完整性校验")
        self.last_output_path = Path(record["path"])
        self.reveal_btn.configure(state="normal")
        summary = (
            f"注入成功！\n"
            f"目标游戏：{record['gameVersion']} ({record['gameBundleId']})\n"
            f"插件版本：v{record['pluginVersion']} ({record.get('pluginBuild') or '-'})\n"
            f"输出文件：{record['path']}\n"
            f"文件大小：{format_bytes(record['bytes'])}\n"
            f"SHA-256：{record['sha256']}\n\n"
            "下一步：将生成的 .ipa 拖入 Sideloadly / SideStore / Feather 等侧载工具签名安装即可。"
        )
        self._set_log(summary)
        messagebox.showinfo("注入成功", f"已生成注入版 IPA：\n{record['path']}", parent=self.root)

    def _on_error(self, error_message):
        self.running = False
        self._set_controls_enabled(True)
        self.progress_var.set(0.0)
        self.status_var.set("注入失败")
        self._set_log(f"注入失败：\n{error_message}")
        messagebox.showerror("注入失败", error_message, parent=self.root)

    def _reveal_output(self):
        if self.last_output_path:
            reveal_in_file_manager(self.last_output_path)

    def _on_close(self):
        if self.running:
            confirm = messagebox.askyesno(
                "注入正在进行中",
                "当前正在写入并校验 IPA，确定要中止并关闭窗口吗？",
                parent=self.root,
            )
            if not confirm:
                return
        self._closed = True
        self.root.destroy()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stock_ipa", nargs="?", type=Path, default=None, help="可选：预填原版脱壳 .ipa 路径")
    parser.add_argument("--plugin", type=Path, default=None, help="可选：指定插件目录或 .zip 路径")
    args = parser.parse_args()

    enable_high_dpi()
    root = tk.Tk()
    InjectorApp(root, initial_ipa=args.stock_ipa, initial_plugin=args.plugin)
    root.mainloop()


if __name__ == "__main__":
    main()
