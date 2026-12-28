#!/bin/sh
# Puts the static files of the web version in site/: the emulator, the official arm64 `puy`
# (compressed) for the page that runs one program, the image of Linux and a snapshot of it for the
# other page, and the licenses of all of it.
#
# IMAGE names the kernel (images/linux.Image by default); its versions are in the file next to it
# with .json, and the license texts of what it contains in the one with .licenses.txt. SOURCES is
# the URL where the source code of the image is. Without both the texts and SOURCES the site must
# not be published (the image is under the GPL): the page says so then, and the release workflow
# stops.
set -eu
cd "$(dirname "$0")/.."
IMAGE=${IMAGE:-images/linux.Image}
SOURCES=${SOURCES:-}
XTERM=6.0.0
FIT=0.11.0
scripts/fetch-puy.sh
[ -f build/xterm.tgz ] || curl -fsSL --retry 3 -o build/xterm.tgz "https://registry.npmjs.org/@xterm/xterm/-/xterm-$XTERM.tgz"
[ -f build/fit.tgz ] || curl -fsSL --retry 3 -o build/fit.tgz "https://registry.npmjs.org/@xterm/addon-fit/-/addon-fit-$FIT.tgz"
sha256sum -c scripts/xterm.sha256
puy build --target linux-x64
puy build --target web --compress

rm -rf site
mkdir -p site/emulator site/licenses site/xterm
cp web/* site/
cp dist/web/puy-arm/puy.js dist/web/puy-arm/*.wasm dist/web/puy-arm/puy-arm.puyc site/emulator/
puy run tools/pack.pas build/puy-arm64/puy site/puy.zst
tar -xzf build/xterm.tgz -C site/xterm --strip-components=2 package/lib/xterm.js package/css/xterm.css
tar -xzf build/fit.tgz -C site/xterm --strip-components=2 package/lib/addon-fit.js

# The image as it is, and the machine at the first prompt. The clock follows the instructions, so
# the snapshot is always the same. Puy has compiled the units it has in common with most programs
cp "$IMAGE" site/linux.zst
dist/linux-x64/puy-arm --linux "$IMAGE" --instruction-clock 10 --until '~ # ' --type "$(cat scripts/warm-up.txt)" \
    --save site/snapshot.zst < /dev/null > build/boot.log

cp LICENSE site/licenses/puy-arm.txt
puy licenses --with-text --include-toolchain --target web > site/licenses/puy-runtime-web.txt
for file in LICENSE NOTICE THIRD-PARTY-NOTICES; do
    cp "build/puy-arm64/$file" "site/licenses/puy-linux-arm64-$file.txt"
done
tar -xzOf build/xterm.tgz package/LICENSE > site/licenses/xterm.txt
tar -xzOf build/fit.tgz package/LICENSE > site/licenses/xterm-addon-fit.txt
if [ -f "$IMAGE.licenses.txt" ]; then
    cp "$IMAGE.licenses.txt" site/licenses/linux-image.txt
else
    SOURCES=
fi
python3 - "$IMAGE.json" "$SOURCES" "$XTERM" "$FIT" <<'P' > site/site.json
import json, sys, tomllib
package = tomllib.load(open('puy.toml', 'rb'))['package']
def puy(name, texts):
    return {
        'name': name, 'version': package['toolchain'], 'license': 'MIT と、含まれるもののライセンス',
        'url': f"https://github.com/puy-lang/puy/releases/tag/v{package['toolchain']}",
        'texts': [{'title': title, 'path': f'licenses/{file}.txt'} for title, file in texts]}
image, sources, xterm, fit = sys.argv[1:]
def part(name, version, license, url, file):
    return {'name': name, 'version': version, 'license': license, 'url': url,
            'texts': [{'title': 'LICENSE', 'path': f'licenses/{file}.txt'}]}
versions = [
    part('puy-arm', package['version'], package['license'], 'https://github.com/tokibito/puy-arm', 'puy-arm'),
    puy('Puy(エミュレーターの実行環境)', [('すべての表示', 'puy-runtime-web')]),
    puy('Puy(中で動く arm64 Linux 版)', [(f, f'puy-linux-arm64-{f}') for f in ('LICENSE', 'NOTICE', 'THIRD-PARTY-NOTICES')]),
]
# What only the page with Linux has
linux = [
    part('xterm.js', xterm, 'MIT', 'https://github.com/xtermjs/xterm.js', 'xterm'),
    part('@xterm/addon-fit', fit, 'MIT', 'https://github.com/xtermjs/xterm.js', 'xterm-addon-fit'),
]
for name in json.load(open(image)):
    if not name['name'].startswith('Puy'):
        texts = [{'title': 'ライセンス', 'path': 'licenses/linux-image.txt'}] if sources else []
        linux.append({**name, 'texts': texts})
json.dump({'versions': versions + [{**v, 'linux': True} for v in linux], 'sources': sources},
          sys.stdout, ensure_ascii=False, indent=1)
P
# Every text must be there
python3 -c "
import json, os
for part in json.load(open('site/site.json'))['versions']:
    for text in part['texts']:
        assert os.path.getsize('site/' + text['path']) > 0"
touch site/.nojekyll
ls -l site site/emulator
