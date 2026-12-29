// The app on a phone and on other screens: the layout, the keys below the terminal, and the size the guest knows:
// node tests/web/mobile.mjs

import { browser, close, playwright, url } from "./browser.mjs";

const check = (ok, what) => {
  if (!ok) throw new Error(what);
};
const context = await browser.newContext(playwright.devices["Pixel 7"]);
const page = await context.newPage();
const problems = [];
page.on("pageerror", (e) => problems.push(String(e)));

const text = () => page.evaluate(() => window.puya64.text);
const until = async (pattern) => {
  try {
    await page.waitForFunction((p) => new RegExp(p).test(window.puya64?.text ?? ""), pattern, { timeout: 10000, polling: 20 });
  } catch {
    throw new Error(`no ${pattern} in the end of ${JSON.stringify((await text()).slice(-200))}`);
  }
};
const tap = (key) => page.tap(`[data-key="${key}"]`);
const shot = (name) => process.env.SHOTS && page.screenshot({ path: `${process.env.SHOTS}/${name}.png` });
const size = () => page.evaluate(() => [window.puya64.terminal.rows, window.puya64.terminal.cols].join(" "));
const layout = async (what) => {
  // The terminal follows the screen a little later; if it never does, the checks below say so
  await page
    .waitForFunction(() => {
      const { bottom } = document.querySelector(".xterm-screen").getBoundingClientRect();
      const { viewportY, baseY } = window.puya64.terminal.buffer.active;
      return bottom <= document.getElementById("terminal").getBoundingClientRect().bottom && viewportY === baseY;
    }, null, { timeout: 5000 })
    .catch(() => {});
  const [shown, newest] = await page.evaluate(() => {
    const { viewportY, baseY } = window.puya64.terminal.buffer.active;
    return [viewportY, baseY];
  });
  check(shown === newest, `${what}: the terminal shows line ${shown} instead of the end at ${newest}`);
  const { width, height, wide, bottom, keys, last, end } = await page.evaluate(() => ({
    width: innerWidth,
    height: innerHeight,
    wide: document.documentElement.scrollWidth,
    bottom: document.getElementById("keys").getBoundingClientRect().bottom,
    last: document.querySelector(".xterm-screen").getBoundingClientRect().bottom,
    end: document.getElementById("terminal").getBoundingClientRect().bottom,
    keys: [...document.querySelectorAll("#keys button")].map((b) => b.getBoundingClientRect().height),
  }));
  check(wide <= width, `${what}: ${wide} px wide on a screen of ${width}`);
  check(last <= end, `${what}: the last line of the terminal ends at ${last}, but there is room to ${end}`);
  check(bottom <= height, `${what}: the keys end at ${bottom} of ${height}`);
  check(Math.min(...keys) >= 36, `${what}: the keys are ${keys} high`);
};
// The guest and the terminal agree on the size, once the page has told it
const agree = async (what) => {
  await page.waitForTimeout(1500);
  await page.keyboard.type("stty size\n");
  const now = await size();
  await until(`stty size\\r\\n${now}\\r\\n[^\\n]*# $`).catch(async () => {
    throw new Error(`${what}: the terminal is ${now}, but ${JSON.stringify((await text()).slice(-200))}`);
  });
  console.log(`${what}: ${now}`);
};

try {
  await page.goto(url);
  await until("# $");
  await layout("upright");
  await page.tap("#terminal");
  await agree("upright");
  check(!(await text()).includes("stty cols"), "the page shows the command that tells the size");
  await shot("upright");

  await page.keyboard.type("echo /etc/initt");
  await tap("tab");
  await until("/etc/inittab");
  await page.keyboard.type("\n");
  await until("/etc/inittab\\r\\n[^\\n]*# $");
  await tap("up");
  await until("# echo /etc/inittab[^\\r\\n]*$");
  await tap("ctrl");
  await page.keyboard.type("c");
  await until("\\^C\\r\\n(\\r\\n)?[^\\n]*# $");
  check((await page.getAttribute('[data-key="ctrl"]', "aria-pressed")) === "false", "Ctrl stays held");

  // As when the keyboard comes up
  const { width, height } = page.viewportSize();
  await page.setViewportSize({ width, height: Math.round(height * 0.58) });
  await page.waitForTimeout(300);
  await layout("keyboard");
  await agree("keyboard");
  await page.keyboard.type("vi /tmp/note\n");
  await until("/tmp/note 1/1");
  await page.keyboard.type("iwritten on a phone");
  await tap("esc");
  await until("- /tmp/note \\[Modified\\]");
  await shot("keyboard-vi");
  // vi of the image always draws 24 lines (FEATURE_VI_WIN_RESIZE is off in v0.1.0)
  const shown = await page.evaluate(() => {
    const buffer = window.puya64.terminal.buffer.active;
    return buffer.getLine(buffer.viewportY + 23)?.translateToString() ?? "";
  });
  check(shown.includes("/tmp/note"), `the status line of vi is not on the screen: ${shown}`);
  await page.keyboard.type(":wq\n");
  await until("# $");
  await page.keyboard.type("cat /tmp/note\n");
  await until("note\\r\\nwritten on a phone\\r\\n");

  await page.setViewportSize({ width: height, height: width });
  await page.waitForTimeout(300);
  await layout("sideways");
  await agree("sideways");
  await shot("sideways");
  await page.setViewportSize({ width, height });
  // What each screen shows fits it, in both views
  for (const [w, h] of [[320, 568], [360, 640], [390, 844], [844, 390], [768, 1024], [1024, 768]]) {
    await page.setViewportSize({ width: w, height: h });
    // A tap before the bar has moved would miss the tab
    await page.waitForFunction((now) => document.body.clientHeight === now, h);
    await page.waitForTimeout(200);
    await page.tap('[data-view="linux"]');
    await page.waitForSelector("#terminal", { state: "visible", timeout: 5000 });
    await layout(`${w} x ${h}`);
    await page.tap('[data-view="program"]');
    const outside = await page.evaluate(() =>
      [...document.querySelectorAll("header *, #view-program *")]
        .filter((e) => e.checkVisibility({ visibilityProperty: true }) && !e.closest("svg, select, pre"))
        .filter((e) => {
          const { left, right, bottom } = e.getBoundingClientRect();
          return left < 0 || right > innerWidth || bottom > innerHeight;
        })
        .map((e) => e.id || e.localName),
    );
    check(outside.length === 0, `${w} x ${h}: ${outside} outside the screen`);
    await shot(`program-${w}`);
  }
  await page.setViewportSize({ width, height });
  await page.waitForFunction((now) => document.body.clientHeight === now, height);
  await page.waitForTimeout(200);
  await page.tap("#run");
  await page.waitForFunction(() => document.getElementById("output").textContent.includes("Hello"), null, { timeout: 60000 });
  await shot("program");
  await page.tap('[data-view="linux"]');
  await page.waitForTimeout(400);
  await layout("back in Linux");

  // A finger scrolls the terminal
  const devtools = await context.newCDPSession(page);
  const touch = (type, y) => devtools.send("Input.dispatchTouchEvent", { type, touchPoints: y === undefined ? [] : [{ x: 200, y }] });
  const line = () => page.evaluate(() => window.puya64.terminal.buffer.active.viewportY);
  const from = await line();
  await touch("touchStart", 300);
  for (let y = 320; y <= 600; y += 20) await touch("touchMove", y);
  await touch("touchEnd");
  check((await line()) < from - 10, `the finger moved the terminal from line ${from} to ${await line()}`);

  await page.waitForTimeout(600); // Chromium takes a tap right after a swipe as the end of the swipe
  await page.tap("#more");
  await shot("menu");
  check(await page.isVisible("#boot"), "the menu does not open");
  await page.tap("#resume");
  check(!(await page.isVisible("#boot")), "the menu stays open");
  await until("# $");
  await page.tap("#about-open");
  await shot("about");
  check(problems.length === 0, problems.join("; "));
  console.log("ok");
} catch (e) {
  console.error(e.message);
  process.exitCode = 1;
} finally {
  await close();
}
