# puy-a64

Object Pascal([Puy](https://github.com/puy-lang/puy))だけで書いた、arm64 のエミュレーター。動かし方は 2 つある。

- **プログラムを 1 つ動かす**: 公式リリースの arm64 Linux 版 `puy` を、無改造で動かす。Linux カーネルは使わず、
  システムコールはエミュレーターが処理する
- **コンピューターを 1 台動かす**(`--linux`): MMU、割り込み、デバイスを備え、本物の Linux 6.18 が起動する。
  イメージには arm64 版の `puy` が入っていて、その中でコンパイルもビルドもできる

```
$ cat hello.pas
program H; begin WriteLn('Hello'); end.
$ puy-a64 puy run hello.pas
Hello
```

```
$ puy-a64 --linux images/linux.Image
~ # puy build primes.pas && ./primes
```

どちらも、端末でもブラウザーでも動く。結果は [REPORT.md](REPORT.md) にまとめた。

## 使い方

Puy 0.4.0 が要る。`puy.lock` に書いた版で動くので、もっと新しい Puy が入っていてもよい(0.4.0 が自動で取得される)。

```
curl -fsSL https://github.com/puy-lang/puy/releases/download/v0.4.0/install.sh | PUY_VERSION=0.4.0 sh
export PATH="$HOME/.puy/bin:$PATH"
puy build
scripts/fetch-puy.sh                               # arm64 版の puy を build/puy-arm64/ に取得
export PATH="$PWD/dist/linux-x64:$PWD/build/puy-arm64:$PATH"
puy-a64 puy run tests/programs/hello.pas
puy-a64 --stats puy run tests/programs/calc.pas    # 終わりに命令数と速度を表示
```

- 名前だけを渡すと、`PATH` から arm64 の実行ファイルを探す。同じ名前の、この計算機用のものは飛ばす
- 動かせるのは、静的リンクで固定アドレス(ET_EXEC)の実行ファイル
- 読み取りはこの計算機のファイルをそのまま使う。書き込みは、作業ディレクトリと `<一時ディレクトリ>/puy-a64-<uid>/` の
  下だけ。ゲストの `PUY_HOME` と `TMPDIR` もそこになる。信頼できないプログラムを閉じ込めるための仕組みではない
- 実装のない命令やシステムコールに当たると、場所と番号を表示して、終了コード 125 で止まる

### Linux を動かす

イメージはリポジトリに入れていない。Releases の `linux.Image` を `images/` に置く(自分で作る方法は下にある)。

```
puy-a64 --linux images/linux.Image                                     # 起動する
puy-a64 --linux images/linux.Image --until '~ # ' --save booted.zst    # プロンプトが出たところを保存する
puy-a64 --linux --resume booted.zst                                    # そこから続ける
puy-a64 --linux --help
```

端末では Ctrl+A x で終わる。`poweroff` でも終わる。RAM は 256 MiB(`--memory` で変更)。ホームディレクトリに `hello.pas`、
`calc.pas`、`primes.pas`、`life.pas` と、テスト付きのパッケージ `greeting` がある。エディターは `vi`。

- `puy build` に要る `puy-runtime` と `puy-stub` もイメージに入っていて、ネットワークは要らない。ほかのターゲット向けの
  ビルドはランタイムの取得が要るので、できない(外へのネットワークはない)
- 計算の多いものは遅い。HTTP を使うプログラムのコンパイルや `puy serve` の開始には 1 分から 3 分、`puy build --compress` で
  作ったものの起動には約 1 分かかる
- 変更は、電源を切るかページを閉じると消える

## 仕組み

| 場所 | 内容 |
| --- | --- |
| `src/Arm/Cpu.pas` | レジスターと命令(整数、分岐、ロードとストア、よく使う NEON) |
| `src/Arm/Simd.pas`、`Floats.pas` | 残りの NEON とスカラーの浮動小数点 |
| `src/Arm/Loop.tmpl`、`Loop.weights`、`System.weights` | 2 つの命令ループの元(操作の本体と、実行の頻度) |
| `tools/genloop.pas` | 命令ループの生成。`scripts/tune-loop.sh` で頻度を測り直す |
| `src/Arm/Memory.pas` | 4 GiB のアドレス空間。触れたページだけがメモリーを使う |
| `src/Arm/Elf.pas` | 実行ファイルの配置と、最初のスタック |
| `src/Arm/Process.pas` | スレッド、ファイル記述子、システムコール |
| `src/Arm/Files.pas` | この計算機のファイルと、ブラウザー用のメモリー上のファイル |
| `src/Arm/Machine.pas` | コンピューターの CPU: 例外、システムレジスター、TLB を通る命令ループ |
| `src/Arm/SystemMemory.pas` | RAM、アドレス変換、TLB |
| `src/Arm/Devices.pas` | GICv2、タイマー、16550 UART、時計 |
| `src/Arm/Boot.pas`、`DeviceTree.pas` | カーネルの配置とデバイスツリー |
| `src/Arm/Snapshot.pas`、`Session.pas`、`Linux.pas` | スナップショット、端末との接続、`--linux` の引数 |
| `image/` | イメージの設定(Buildroot) |
| `web/` | 1 ページのアプリ。「Linux」と「プログラム」(`#program`)の 2 画面を切り替える。エミュレーターは Worker で動く |

コンピューターのアドレスは QEMU の `virt` に合わせた: GIC 0x08000000、UART 0x09000000(こちらは 16550)、時計 0x09010000、
RAM 0x40000000 から。電源は PSCI(HVC)。

## テスト

```
sudo apt-get install -y qemu-user-static qemu-system-arm gcc-aarch64-linux-gnu
scripts/build-tests.sh          # 比較に使うゲストのプログラムを作る
puy build && puy test           # qemu と結果を比べる。Linux のテストには images/linux.Image が要る
scripts/build-site.sh           # site/ に静的ファイル一式を作る
node tests/web/run.mjs          # Playwright が要る。ブラウザーで操作する
node tests/web/linux.mjs        # Linux の画面で puy、vi、起動から電源断まで
node tests/web/mobile.mjs       # スマートフォンの画面で操作する
```

qemu は比較の相手にだけ使う。命令のテストは、`tests/data/` にある形の命令をランダムに変形し、1 命令ごとの
レジスター、フラグ、メモリーを比べる。MMU、例外、割り込みは、OS なしのプログラム(`tests/programs/bare.c`)を
`qemu-system-aarch64` でも動かして、出力を比べる。Linux のテストは、カーネルのログに panic や Oops がないことも確かめる。
`tools/coverage.pas` は、実装のない命令を一覧から見つける。

## イメージを作る

```
image/build.sh
```

Buildroot で作る(4 コアで約 40 分)。`build/release/` に次のものができ、`images/` にも写される。

- `linux.Image`: カーネル(Zstandard で圧縮)。BusyBox と、公式リリースの arm64 版 `puy` 一式を initramfs に持つ
- `linux.Image.json`: ページに表示するバージョンとライセンス
- `linux.Image.licenses.txt`: イメージに入っているもののライセンス文
- `linux-sources.tar`: 対応するソースコード一式。`make legal-info` が集めたもの、Buildroot 本体、`image/` の設定
- `SHA256SUMS`

## 公開する

最初の 1 回だけ、GitHub で次の設定をする。

1. Settings → Pages → Build and deployment の Source を「GitHub Actions」にする
2. Settings → Environments → `github-pages` → Deployment branches and tags に、タグの規則 `v*` を加える

**イメージを変えないとき:** `puy.toml` のバージョンを上げ、`v0.3.1` のようなタグでリリースを公開する。ファイルの添付は
要らない。`.github/workflows/release.yml` が、`image/RELEASE` に書いたリリースからイメージを取得してテストし、実行ファイルと
サイトの zip を新しいリリースに添付して、Pages にデプロイする。「プログラム」の画面で動かす arm64 版の `puy` は、Puy の公式
リリースから取得し、SHA-256 を確かめる。

**イメージを変えるとき(v0.3.0 の公開も):**

1. `image/RELEASE` を新しいタグに、`puy.toml` のバージョンも合わせて変え、main に入れる
2. Actions の「Image」を手で実行する。イメージを作って動かし、必要なファイルをすべて添付した下書きのリリースができる
3. 下書きを確かめて公開する。あとは上と同じワークフローが進める

手元で作るなら、`image/build.sh` の後、`build/release/` のファイルを**すべて**下書きに添付する。

```
gh release create v0.3.0 --draft --title v0.3.0 build/release/*
```

大きいファイルは Releases だけに置く。Actions の artifact は、Pages が必要とするサイト一式(約 45 MB)だけで、
保持期間は 1 日、デプロイの後にすぐ消す。

`site/` は相対パスだけの静的ファイルなので、ほかの静的サーバーに置いても動く。

## ライセンス

puy-a64 は MIT(`LICENSE`)。リポジトリに `puy` の実行ファイルは入れていない。配布物には次のものが入る。

| 配布物 | 入っているもの | 表示 |
| --- | --- | --- |
| 実行ファイルの zip | Puy の実行環境 | zip の `THIRD-PARTY-LICENSES.txt` |
| サイト | Puy の実行環境(Web 用)、公式リリースの arm64 Linux 版 `puy`(Zstandard で圧縮しただけのもの)、xterm.js(MIT)、下のイメージとそのスナップショット | `licenses/`。ページからリンクする |
| `linux.Image` | Linux(GPL-2.0-only)、BusyBox(GPL-2.0-only、一部 bzip2-1.0.6)、musl(MIT)、公式リリースの arm64 Linux 版 `puy` 一式 | `linux.Image.licenses.txt` と、`image/RELEASE` のリリースの `linux-sources.tar` |

イメージを配るリリースには、必ず同じビルドの `linux-sources.tar` を添付する。そのイメージを使うサイトやリリースがある間は
消さない。ワークフローは、これがないか `SHA256SUMS` と合わなければ止まる。

- Puy は MIT。実行環境に含まれる第三者のものの表示は、`puy licenses --with-text --include-toolchain` で書き出す。
  arm64 版の `puy` の表示は、公式アーカイブの `NOTICE` と `THIRD-PARTY-NOTICES` を写す
- qemu と gcc はテストで使うだけで、配布しない
- 仕様書との関係、特許、商標については [LEGAL.md](LEGAL.md)(英語)にまとめた。Arm Limited とは関係のない、非公式のプロジェクト

| 文書 | 内容 |
| --- | --- |
| [REPORT.md](REPORT.md) | 到達点、性能、Puy の評価 |
| [FRICTION.md](FRICTION.md) | Puy の不具合、不足、遅い箇所(再現コード付き) |
| [DECISIONS.md](DECISIONS.md) | 実装の判断 |
| [LEGAL.md](LEGAL.md) | ライセンス、特許、商標(英語) |
| [LATER.md](LATER.md) | やらなかったこと |
| [PROGRESS.md](PROGRESS.md) | 各段階の時刻 |
