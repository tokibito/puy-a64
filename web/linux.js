// The view with Linux: a terminal (xterm.js) for the emulator, which runs in a Worker (linux-worker.js)
// so that the page answers at once whatever the guest does.

const $ = (id) => document.getElementById(id);
const { Terminal } = window;
const { FitAddon } = window.FitAddon;

const touch = matchMedia("(pointer: coarse)").matches;
const terminal = new Terminal({
  cursorBlink: true,
  fontFamily: 'ui-monospace, "Cascadia Mono", Menlo, Consolas, "Roboto Mono", "DejaVu Sans Mono", monospace',
  fontSize: touch ? 13 : 14,
  scrollback: 5000,
  theme: { background: "#0c0e12", foreground: "#d7dae0", cursor: "#8ab8ff", selectionBackground: "#3a4d70" },
});
const fit = new FitAddon();
terminal.loadAddon(fit);
let fitting = 0;

function fitTerminal() {
  if ($("view-linux").inert) return; // the other view is shown
  fit.fit();
  tellSize();
}

const encoder = new TextEncoder();
let worker = null;
let running = false;

// The serial line cannot tell the guest the size of the terminal, so the page types `stty` at a
// prompt where nothing has been typed yet, and does not show it. What the user types meanwhile
// waits.
const prompt = /(^|\n)\S* # $/;
let told = "";
let telling = null; // what the guest has answered so far
let waiting = []; // what the user typed meanwhile
let typed = false; // since the last prompt
let tellingTimer = 0;

function tellSize() {
  const size = `cols ${terminal.cols} rows ${terminal.rows}`;
  if (!running || telling !== null || typed || size === told || !prompt.test(page.text.slice(-200))) return;
  // The first time also the clock, which stood still in the snapshot
  const line = told === "" ? `stty ${size}; hwclock -s -u\n` : `stty ${size}\n`;
  told = size;
  telling = "";
  worker.postMessage({ input: encoder.encode(line) });
  tellingTimer = setTimeout(endTelling, 5000);
}

function endTelling() {
  clearTimeout(tellingTimer);
  telling = null;
  for (const bytes of waiting.splice(0)) send(bytes);
  tellSize(); // it may have changed again
}

function show(output) {
  if (telling !== null) {
    telling += output;
    if (/\n\S* # $/.test(telling)) endTelling();
    return;
  }
  page.text += output;
  terminal.write(output);
  if (prompt.test(page.text.slice(-200))) {
    typed = false;
    tellSize();
  }
}

function setStatus(state, text) {
  $("status").dataset.state = state;
  $("status").textContent = text;
  $("loading").hidden = state !== "loading";
  $("stopped").hidden = state !== "stopped";
  $("stopped-text").textContent = text;
}

// What the tests and the measurements read
const page = (window.puya64 = { terminal, text: "", startedAt: 0, firstOutputAt: 0, report: "" });

function start(resume) {
  worker?.terminate();
  terminal.reset();
  page.text = "";
  page.report = "";
  page.firstOutputAt = 0;
  page.startedAt = performance.now();
  running = true;
  told = "";
  telling = null;
  waiting = [];
  typed = false;
  clearTimeout(tellingTimer);
  setStatus("loading", "読み込んでいます…");
  worker = new Worker("linux-worker.js", { type: "module" });
  worker.onmessage = ({ data }) => {
    if (data.output !== undefined) {
      if (page.firstOutputAt === 0) {
        page.firstOutputAt = performance.now();
        setStatus("running", "動いています");
      }
      show(data.output);
    } else if (data.error !== undefined) {
      page.report += data.error;
    } else {
      running = false;
      setStatus("stopped", data.failure ?? "電源が切れました");
    }
  };
  worker.onerror = (e) => {
    running = false;
    setStatus("stopped", `動かせませんでした: ${e.message}`);
  };
  worker.postMessage({ resume });
  // On a phone this would bring the keyboard up over the page
  if (!touch) terminal.focus();
}

function send(bytes) {
  if (!running) return;
  if (telling !== null) {
    waiting.push(bytes);
    return;
  }
  typed = true;
  worker.postMessage({ input: bytes });
}

// The keys below the terminal. Ctrl holds for the next key
const control = document.querySelector('[data-key="ctrl"]');
const holdControl = (on) => control.setAttribute("aria-pressed", String(on));
const arrows = { up: "A", down: "B", right: "C", left: "D" };
$("keys").addEventListener("pointerdown", (e) => e.preventDefault()); // the terminal keeps the focus
$("keys").addEventListener("click", ({ target }) => {
  const { key } = target.dataset;
  if (key === undefined) return;
  if (key === "ctrl") {
    holdControl(control.getAttribute("aria-pressed") !== "true");
    terminal.focus();
    return;
  }
  const arrow = `\x1b${terminal.modes.applicationCursorKeysMode ? "O" : "["}${arrows[key]}`;
  send(encoder.encode({ esc: "\x1b", tab: "\t" }[key] ?? arrow));
  holdControl(false);
});
terminal.onData((text) => {
  if (control.getAttribute("aria-pressed") === "true") {
    holdControl(false);
    if (/^[@-_a-z]$/.test(text)) text = String.fromCharCode(text.charCodeAt(0) & 31);
  }
  send(encoder.encode(text));
});
terminal.onBinary((text) => send(Uint8Array.from(text, (c) => c.charCodeAt(0))));

const restart = (resume) => {
  $("actions").hidePopover?.();
  start(resume);
};
// xterm.js does not scroll with a finger
let finger = null;
$("terminal").addEventListener("touchstart", ({ touches }) => {
  finger = touches.length === 1 ? touches[0].clientY : null;
}, { passive: true, capture: true });
$("terminal").addEventListener("touchmove", (e) => {
  if (finger === null || e.touches.length !== 1) return;
  const height = $("terminal").querySelector(".xterm-screen").clientHeight / terminal.rows;
  const lines = Math.trunc((finger - e.touches[0].clientY) / height);
  if (lines === 0) return;
  finger -= lines * height;
  terminal.scrollLines(lines);
}, { passive: true, capture: true });

$("boot").addEventListener("click", () => restart(false));
$("resume").addEventListener("click", () => restart(true));
$("restart").addEventListener("click", () => restart(true));

let opened = false;

// Called whenever the view is shown; the first time it starts Linux
export function openLinux() {
  if (opened) {
    fitTerminal();
    if (!touch) terminal.focus();
    return;
  }
  opened = true;
  terminal.open($("terminal"));
  fitTerminal();
  new ResizeObserver(() => {
    clearTimeout(fitting);
    // The keyboard of a phone comes up in steps
    fitting = setTimeout(fitTerminal, 100);
  }).observe($("terminal"));
  start(!new URLSearchParams(location.search).has("boot"));
}

// Whether the shell waits for a command and nothing has been typed yet
export const takesCommand = () => running && !typed && prompt.test(page.text.slice(-200));

export function runExample(line) {
  if (!takesCommand()) return;
  send(encoder.encode(`${line}\n`));
  if (!touch) terminal.focus();
}
