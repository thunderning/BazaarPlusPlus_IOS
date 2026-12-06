document.addEventListener("click", event => {
  if (event.target.closest("#close"))
    globalThis.webkit?.messageHandlers.catalog.postMessage({ action: "close" });
});
document.addEventListener("keydown", event => {
  if (event.key === "Escape") document.getElementById("close")?.click();
});
