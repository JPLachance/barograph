// Saves a picture of a dashboard, all panels, to look at a change without a Mac.
// Needs Playwright, which Claude Code's cloud sessions have.
//
// Usage: scripts/tests/demo-stack.sh node scripts/tests/screenshot.js barograph-overview /tmp/overview.png
const { chromium } = require('playwright');

const [dashboard, file] = process.argv.slice(2);
(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage();
  const answer = await page.goto(`${process.env.BAROGRAPH_URL}/api/dashboards/uid/${dashboard}`);
  if (!answer.ok()) throw new Error(`no dashboard ${dashboard}`);
  // Grafana draws only the panels in the window. A grid row is 30 pixels, and 8 between two rows.
  const rows = Math.max(...(await answer.json()).dashboard.panels.map((p) => p.gridPos.y + p.gridPos.h));
  await page.setViewportSize({ width: 1600, height: rows * 38 + 150 });
  await page.goto(`${process.env.BAROGRAPH_URL}/d/${dashboard}?kiosk&from=now-6h&to=now`);
  await page.waitForLoadState('networkidle');
  await page.screenshot({ path: file });
  await browser.close();
})().catch((error) => { console.error(error.message); process.exit(1); });
