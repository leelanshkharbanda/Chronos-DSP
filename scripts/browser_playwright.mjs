import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const require = createRequire(import.meta.url);
const installBrowser = "npm --prefix qa/browser run install:chromium";

function resolveIfInstalled(candidate) {
  try {
    return require.resolve(candidate);
  } catch (error) {
    if (error.code !== "MODULE_NOT_FOUND") throw error;
  }
}

async function loadPlaywright() {
  if (process.env.PLAYWRIGHT_MODULE) {
    return import(pathToFileURL(process.env.PLAYWRIGHT_MODULE).href);
  }

  const candidates = [
    "../qa/browser/node_modules/playwright",
    "playwright", // Normal resolution, including NODE_PATH for legacy callers.
    "../tools/ui_oracle/node_modules/playwright",
    "../../tools/ui_oracle/node_modules/playwright",
    "../../../tools/ui_oracle/node_modules/playwright"
  ];

  for (const candidate of candidates) {
    const entry = resolveIfInstalled(candidate);
    if (entry) return require(entry);
  }

  throw new Error(
    "Playwright is not installed. From the repository root, run:\n" +
      "  npm --prefix qa/browser ci --include=dev --ignore-scripts --no-audit --no-fund\n" +
      `  ${installBrowser}`
  );
}

export async function launchChromium(options = {}) {
  const { chromium } = await loadPlaywright();

  try {
    return await chromium.launch(options);
  } catch (error) {
    throw new Error(
      `Could not start Chromium. To install the pinned browser, run:\n  ${installBrowser}\n${error.message}`,
      { cause: error }
    );
  }
}
