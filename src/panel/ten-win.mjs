import { startCore } from "./core-runtime.mjs";
import { createTenWinPanel } from "./ten-win-panel.mjs";

const panel = createTenWinPanel({
  root: document,
  getCore: startCore,
  standalone: true,
});

globalThis.reopenTenWin = nextRun => {
  void panel.open(nextRun);
};

try {
  await panel.open(globalThis.tenWinRun);
} catch (error) {
  console.error(error);
}
