function span(className, text = "") {
  const node = document.createElement("span");
  node.className = className;
  node.textContent = text;
  return node;
}

export function createArtCache() {
  return {
    missing: new Set(),
    loaded: new Set(),
    reset() {
      this.missing.clear();
      this.loaded.clear();
    },
  };
}

export function cardArt(row, lazy, artCache) {
  const missingLiveArt = artCache instanceof Set ? artCache : artCache?.missing;
  const loadedLiveArt = artCache instanceof Set ? null : artCache?.loaded;
  const art = span(`art ${row.type} ${row.size}`);
  const missing = span("missing", "暂无卡图");
  const picture = (source, className) => {
    const image = document.createElement("img");
    image.className = className;
    image.alt = lazy ? "" : row.name;
    image.loading = lazy ? "lazy" : "eager";
    image.decoding = "async";
    image.src = source;
    return image;
  };
  const mountFallback = () => {
    const fallback = row.art ? picture(row.art, "image") : missing;
    if (row.art) fallback.addEventListener("error", () => fallback.replaceWith(missing), { once: true });
    return fallback;
  };

  if (row.currentArt && loadedLiveArt?.has(row.currentArt)) {
    const current = picture(row.currentArt, "image live-image loaded");
    current.addEventListener("error", () => {
      loadedLiveArt.delete(row.currentArt);
      missingLiveArt?.add(row.currentArt);
      current.replaceWith(mountFallback());
    }, { once: true });
    art.append(current);
  } else {
    const fallback = mountFallback();
    art.append(fallback);
    if (row.currentArt && (!lazy || !missingLiveArt?.has(row.currentArt))) {
      const current = picture(row.currentArt, "image live-image");
      current.addEventListener("load", () => {
        missingLiveArt?.delete(row.currentArt);
        loadedLiveArt?.add(row.currentArt);
        fallback.remove();
        missing.remove();
        current.classList.add("loaded");
      }, { once: true });
      current.addEventListener("error", () => {
        missingLiveArt?.add(row.currentArt);
        current.remove();
      }, { once: true });
      art.append(current);
    }
  }

  if (row.type === "Item") {
    const frame = document.createElement("img");
    frame.className = "frame";
    const framePath = `art/frame-${row.tier}-${row.size ?? "Small"}`;
    frame.src = `${framePath}.webp`;
    art.style.setProperty("--frame-opening", `url("${framePath}-opening.webp")`);
    frame.alt = "";
    frame.loading = lazy ? "lazy" : "eager";
    frame.decoding = "async";
    frame.addEventListener("error", () => frame.remove(), { once: true });
    art.append(frame);
  }
  if (row.badge) art.append(span("badge", row.badge));
  return art;
}
