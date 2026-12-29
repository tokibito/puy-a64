// The frame of the app: the two views, the dialog, and the height of the screen. Both views stay in
// one page, so Linux goes on while the other one is shown.

import { openLinux, runExample, takesCommand } from "./linux.js";
import { listVersions } from "./versions.js";
import "./program.js";

const $ = (id) => document.getElementById(id);

// The keyboard of iOS covers the page instead of resizing it, and may scroll it
const { visualViewport } = window;
function followScreen() {
  if (visualViewport.scale > 1.01) return; // zoomed in by the user
  const { style } = document.documentElement;
  style.setProperty("--height", `${visualViewport.height}px`);
  style.setProperty("--top", `${visualViewport.offsetTop}px`);
}
if (visualViewport) {
  visualViewport.addEventListener("resize", followScreen);
  visualViewport.addEventListener("scroll", followScreen);
  followScreen();
}

function showView() {
  const name = location.hash === "#program" ? "program" : "linux";
  document.body.dataset.view = name;
  for (const link of document.querySelectorAll("nav a")) {
    if (link.dataset.view === name) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
  $("view-program").hidden = name !== "program";
  // xterm.js stops drawing without a layout and then takes a wrong size, so this one keeps its own
  $("view-linux").inert = name !== "linux";
  // Linux, which is big, is not loaded before it is looked at
  if (name === "linux") openLinux();
}
window.addEventListener("hashchange", showView);
showView();

const about = $("about");
$("about-open").addEventListener("click", () => {
  const ready = takesCommand();
  for (const button of $("examples").children) button.disabled = !ready;
  $("examples-wait").hidden = ready;
  about.showModal();
});
// The backdrop belongs to the dialog; what is in it covers the rest
about.addEventListener("click", ({ target }) => target === about && about.close());
$("examples").addEventListener("click", ({ target }) => {
  if (target.localName !== "button") return;
  about.close();
  location.hash = "#linux";
  runExample(target.textContent);
});

const site = await (await fetch("site.json")).json();
listVersions($("versions"), site.versions);
if (site.sources) {
  $("source-code").href = site.sources;
} else {
  $("sources").textContent =
    "手元のイメージで作ったサイトです。対応するソースコードを用意していないので、公開しないでください。";
}
