// Opens the page (site/, from scripts/build-site.sh) in a headless Chromium, served as plain files
// under /puy-arm/, and uses Linux: node tests/web/linux.mjs

import { close, page, problems, traffic, url } from "./browser.mjs";

let seen = 0;
const expect = async (text, timeout = 60000) => {
  try {
    await page.waitForFunction(([t, from]) => window.puyarm?.text.indexOf(t, from) >= 0, [text, seen], { timeout, polling: 20 });
  } catch {
    const all = await page.evaluate(() => window.puyarm?.text);
    throw new Error(`no "${text}" after: ${JSON.stringify(all?.slice(seen))} ${problems.join("; ")}`);
  }
  const all = await page.evaluate(() => window.puyarm.text);
  const from = seen;
  seen = all.indexOf(text, from) + text.length;
  return all.slice(from, seen);
};
const type = (text) => page.keyboard.type(text);
const command = async (line) => {
  await type(line);
  await page.keyboard.press("Enter");
  await expect(`${line}\r\n`);
  return expect("# ");
};
const check = (ok, what) => {
  if (!ok) throw new Error(what);
};
const useShell = async () => {
  const name = await command("uname -a");
  check(name.includes("aarch64"), name);
  const cpu = await command("cat /proc/cpuinfo");
  check(cpu.includes("asimd"), cpu);
};

try {
  // The snapshot, which the page goes on from by itself
  const opened = Date.now();
  await page.goto(url);
  // The console of the snapshot is written at once, so the prompt is live when a command answers
  await expect("# ");
  const prompt = Date.now() - opened;
  await useShell();
  console.log(`snapshot: prompt after ${prompt} ms, ${traffic.bytes} bytes transferred`);

  // The time goes on: 2 seconds of the guest are 2 seconds of the page
  const before = Date.now();
  const slept = await command("cat /proc/uptime; sleep 2; cat /proc/uptime");
  const elapsed = Date.now() - before;
  const times = [...slept.matchAll(/^(\d+\.\d+) /gm)].map((m) => Number(m[1]));
  check(times.length === 2 && Math.abs(times[1] - times[0] - 2) < 0.7, `the time of the guest: ${slept}`);
  check(elapsed >= 1900 && elapsed < 4000, `sleep 2 took ${elapsed} ms`);

  // Its clock is right, although it stood still in the snapshot
  const date = Number((await command("date +%s")).match(/^(\d{9,})\r?$/m)[1]);
  check(Math.abs(date - Date.now() / 1000) < 5, `the date of the guest is ${date}`);

  // Puy compiles, runs and builds
  const timed = async (line, ...expected) => {
    const start = Date.now();
    const text = await command(line);
    for (const part of expected) check(text.includes(part), text);
    console.log(`${line}: ${((Date.now() - start) / 1000).toFixed(1)} s`);
  };
  await timed("puy run hello.pas", "Hello");
  await timed("puy build primes.pas", "built `primes`");
  await timed("./primes | tail -n 1", "17 primes");
  await timed("puy run calc.pas", "385 144 55.000", "42 puy 1.41");
  await timed("cd greeting", "");
  await timed("puy test", "1 ok; 0 failed");
  await timed("puy build", "built `dist/linux-arm64/greeting`");
  await timed("dist/linux-arm64/greeting Puy", "Hello, Puy!");
  await timed("cd", "");
  if (process.env.SCREENSHOT) await page.screenshot({ path: process.env.SCREENSHOT.replace(".png", "-puy.png") });

  // Linux goes on while the other view is shown, and its terminal keeps its size
  const size = () => page.evaluate(() => `${window.puyarm.terminal.rows} ${window.puyarm.terminal.cols}`);
  const sizeBefore = await size();
  await type("sleep 1; echo went on\n");
  await page.click('[data-view="program"]');
  await page.waitForSelector("#source", { state: "visible", timeout: 5000 });
  await page.waitForSelector("#terminal", { state: "hidden", timeout: 5000 });
  await expect("\r\nwent on\r\n");
  await page.waitForTimeout(300);
  await page.click('[data-view="linux"]');
  await page.waitForSelector("#terminal", { state: "visible", timeout: 5000 });
  check((await size()) === sizeBefore, `the terminal was ${sizeBefore} and is ${await size()}`);

  // An example of the dialog
  await page.click("#about-open");
  await page.click("#examples button:first-child");
  await expect("puy run hello.pas\r\n");
  await expect("Hello\r\n");
  await expect("# ");
  await page.click("#about-open");
  if (process.env.SCREENSHOT) await page.screenshot({ path: process.env.SCREENSHOT.replace(".png", "-about.png") });
  await page.keyboard.press("Escape");
  await page.focus("#terminal textarea");

  // The page answers while the guest is busy
  await type("i=0; while [ $i -lt 3000 ]; do i=$((i+1)); done; echo $i\n");
  await expect("echo $i\r\n");
  const lag = await page.evaluate(async () => {
    let worst = 0;
    let last = performance.now();
    for (let i = 0; i < 60; i++) {
      await new Promise((resolve) => setTimeout(resolve, 10));
      const now = performance.now();
      worst = Math.max(worst, now - last - 10);
      last = now;
    }
    return worst;
  });
  check(lag < 200, `the page stood still for ${lag} ms`);
  await expect("3000\r\n");
  await expect("# ");
  console.log(`busy guest: the page was late by ${lag.toFixed(0)} ms at most`);

  // Ctrl+C, completion with Tab, and vi
  await type("while true; do :; done\n");
  await expect("done\r\n");
  await page.keyboard.press("Control+c");
  await expect("^C");
  await expect("# ");
  await type("echo /etc/initt");
  await page.keyboard.press("Tab");
  await expect("/etc/inittab");
  await page.keyboard.press("Enter");
  await expect("/etc/inittab\r\n");
  await expect("# ");
  await type("vi /tmp/note\n");
  await expect("/tmp/note 1/1");
  await type("iwritten in vi");
  await page.keyboard.press("Escape");
  await expect("- /tmp/note [Modified]");
  if (process.env.SCREENSHOT) await page.screenshot({ path: process.env.SCREENSHOT.replace(".png", "-vi.png") });
  await type(":wq\n");
  await expect("# ");
  check((await command("cat /tmp/note")).includes("written in vi"), "vi did not write the file");
  console.log("Ctrl+C, Tab and vi work");
  const complaints = await command("dmesg | grep -cE 'panic|Oops|BUG:|WARNING:|Call trace'");
  check(/^0\r?$/m.test(complaints), `the kernel complains: ${await command("dmesg | tail -n 40")}`);

  // From the start
  seen = 0;
  const pressed = Date.now();
  await page.click("#boot");
  await page.waitForFunction(() => window.puyarm.text === "" || window.puyarm.text.includes("Linux version"));
  await expect("Linux version");
  await expect("Run /init");
  await expect("# ", 120000);
  console.log(`boot: prompt after ${Date.now() - pressed} ms`);
  await useShell();
  await type("poweroff\n");
  await expect("Power down");
  await page.waitForFunction(() => document.getElementById("status").textContent === "電源が切れました");
  console.log(`boot: ${(await page.evaluate(() => window.puyarm.report)).trim()}`);
  check(await page.isVisible("#restart"), "nothing offers to start again");
  const versions = await page.textContent("#versions");
  for (const name of ["puy-arm", "Puy", "Linux", "BusyBox", "musl", "xterm.js"]) check(versions.includes(name), versions);
  seen = 0;
  await page.click("#restart");
  await page.waitForFunction(() => document.getElementById("status").dataset.state === "running");
  await page.goto(`${url}linux.html?boot`);
  await page.waitForURL(`${url}?boot`);
  check(problems.length === 0, problems.join("; "));
  if (process.env.SCREENSHOT) await page.screenshot({ path: process.env.SCREENSHOT });
  console.log("ok");
} catch (e) {
  console.error(e.message);
  process.exitCode = 1;
} finally {
  await close();
}
