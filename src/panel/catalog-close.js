document.addEventListener("click", event => {
  if (!globalThis.__catalogReady && event.target.closest("#close"))
    globalThis.webkit?.messageHandlers?.catalog?.postMessage({ action: "close" });
});
document.addEventListener("keydown", event => {
  if (!globalThis.__catalogReady && event.key === "Escape")
    document.getElementById("close")?.click();
});
