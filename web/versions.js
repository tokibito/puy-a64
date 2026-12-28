// Lists what a page contains, with its versions and licenses.

export function listVersions(list, versions) {
  for (const { name, version, license, url, texts } of versions) {
    const item = document.createElement("li");
    const link = document.createElement("a");
    link.href = url;
    link.textContent = `${name} ${version}`.trim();
    item.append(link, ` (${license}): `);
    texts.forEach(({ title, path }, i) => {
      const text = document.createElement("a");
      text.href = path;
      text.textContent = title;
      item.append(i ? "、" : "", text);
    });
    list.append(item);
  }
}
