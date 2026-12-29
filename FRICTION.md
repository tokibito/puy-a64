# FRICTION

Puy 0.3.0 で puy-a64 を書いていて見つけたもの。A-06 からは 0.4.0 で見つけた。各項目の本文は 0.3.0 での記録で、0.4.0 で
確かめ直した結果は次の表にある。[puy-rv の FRICTION.md](https://github.com/tokibito/puy-rv/blob/main/FRICTION.md)
にあるもの(R-01 から R-11)は、番号だけで参照する。重要度順のまとめは `REPORT.md` にある。

- 種類: **不具合** / **不足** / **性能** / **書きにくさ**
- 影響: 高(設計を変えた) / 中(迂回できるが手間か損失がある) / 低
- 時間は開発機(4 コアの仮想マシン)での値

計算が間違うような、新しい不具合は見つからなかった。

## Puy 0.4.0 での状態

| 番号 | 状態 | 0.4.0 で確かめたことと、puy-a64 の対応 |
| --- | --- | --- |
| A-01 表示の不足 | 解消 | `THIRD-PARTY-NOTICES` に musl と Rust の標準ライブラリが入り、`puy licenses --with-text --include-toolchain` で書き出せる。`licenses/puy-libraries.txt` と `scripts/fetch-notices.sh` をやめた |
| A-02 ビット列 | 解消 | `Double.ToBits` と `FromBits`。100 万回の `ToBits` は 44 ms。`TMemoryStream` をやめた |
| A-03 ファイルの情報 | 解消 | `TFile.GetInfo` と `GetSymLinkTarget`。`stat`、`readlink`、ディレクトリの一覧が本当の値を返す。A-06 が残る |
| A-04 乗算の上位 | 解消 | `MultiplyHigh` を `UMULH` と `SMULH` に使う |
| A-05 名前の衝突 | 残る | 同じ `E2502`。メッセージは、単位の名前を付ける直し方を示す |
| R-01 `case` | 解消 | 二分探索になった。命令ループでは、頻度の木のほうが約 5 % 速いので、生成を続ける(DECISIONS.md D-11) |
| R-05 算術右シフト | 解消 | `ShiftRightArithmetic` に替えた |
| R-06 一括変換 | 解消 | `Puy.Bytes` と `TArray.Copy` を、実行ファイルのページ、`read` と `write` に使う |
| R-07 範囲検査 | 残る | 計算をする単位の `{$R-}{$Q-}` はそのまま |
| R-11 表示が分からない | 解消 | A-01 と同じ |

## A-01 不足・中: 公式の配布物の第三者表示に、musl と Rust の標準ライブラリの項目がない

linux-arm64 版の `puy` は musl を静的リンクするが、`THIRD-PARTY-NOTICES` に musl の項目はない(`libm` クレートの表示が、
移植元として触れるだけ)。Rust の標準ライブラリと、その中の `addr2line`、`gimli`、`miniz_oxide`、`rustc-demangle` などの
項目もない。どちらも MIT なので、再配布には著作権表示が要る。

```
grep -n musl build/puy-arm64/THIRD-PARTY-NOTICES
grep -nE '^(addr2line|gimli|miniz_oxide|rustc-demangle) ' build/puy-arm64/THIRD-PARTY-NOTICES    # 何も出ない
grep -aoE '/rust/deps/[a-z0-9_.-]+' build/puy-arm64/puy | sort -u
```

迂回: `licenses/puy-libraries.txt` を自分で用意した。

## A-02 性能・中: 浮動小数点数とビット列を変換する API がない

`DoubleToInt64Bits` に当たるものが見つからず、`TMemoryStream` を経由した。1 往復で約 1.4 マイクロ秒かかる。

```pascal
program A02;
uses System.Diagnostics, System.Classes;
begin
  var M := TMemoryStream.Create;
  var Watch := TStopwatch.StartNew;
  var Sum: Int64 := 0;
  for var I := 1 to 1000000 do
  begin
    M.Position := 0;
    M.WriteData(Double(I));
    M.Position := 0;
    var Bits: Int64 := 0;
    M.ReadData(Bits);
    Sum := Sum xor Bits;
  end;
  WriteLn(Sum, ' ', Watch.ElapsedMilliseconds, ' ms'); // 約 1400 ms
end.
```

## A-03 不足・中: ファイルのモード、inode、リンク数、リンク先が分からない

`TFileSystemInfo` にあるのは種類、大きさ、読み取り専用かどうか、時刻だけ。`stat` と `readlink` を正しく作れない。

```pascal
program A03;
uses System.IOUtils;
begin
  // 実行できるファイルかどうかも、リンク先の名前も分からない
  WriteLn(TFileAttribute.faSymLink in TFile.GetAttributes('/proc/self/exe', False));
end.
```

迂回: 決め打ちの値を返す(DECISIONS.md D-05)。

## A-04 不足・低: 64 ビットの乗算の上位 64 ビットを得る手段がない

`UMULH` と `SMULH` は、32 ビットずつに分けて 4 回掛ける。

```pascal
program A04;
{$Q-}
begin
  var A := UInt64(1) shl 63;
  WriteLn(A * 6); // 0。上位の 3 は失われる
end.
```

## A-05 書きにくさ・低: `System.SysUtils` の名前と衝突しやすい

`TFileKind` や `TFileSystem` を自分の単位で宣言すると、使う側で `E2502` になる。後の `uses` が優先されないため。
`TFileKind` のような一般的な名前が、`System.SysUtils` を使うだけで見える。

`Kinds.pas` はパッケージの `src/` に置く。

```pascal
unit Kinds;
interface
type
  TFileKind = (Pipe, Socket);
implementation
end.
```

```pascal
program A05;
uses Kinds, System.SysUtils;
begin
  WriteLn(Ord(TFileKind.Pipe)); // E2502
end.
```

迂回: 別の名前にした。

## A-06 不足・低: `stat` を作るのに、まだ分からない値がある(0.4.0)

`TFileSystemInfo` に、デバイスの番号(`st_rdev`)と、割り当てられたブロックの数がない。`fkOther` は、デバイス、ソケット、
名前付きパイプを区別しない。

```pascal
program A06;
uses System.IOUtils, System.SysUtils;
begin
  WriteLn(TFile.GetInfo('/dev/null').Kind = TFileKind.fkOther); // 文字デバイスかどうかは分からない
end.
```

迂回: `fkOther` はすべて文字デバイスと答え、ブロックの数は大きさから計算する。

## A-07 不足・低: 端末の今の設定を読めず、大きさが 0 の端末で例外になる(0.4.0)

`TConsole` で分かるのは、端末かどうかと大きさだけで、エコーなどの設定(`tcgetattr`)は読めない。大きさがまだ設定されていない
端末(`script` や、作ったばかりの擬似端末)では、`TConsole.Size` が `ENotSupportedException` になる。端末がない場合と同じ
例外なので、先に `IsTerminal` で確かめないと区別できない。

```pascal
program A07;
uses Puy.Console;
begin
  WriteLn(TConsole.Size.Columns); // stty cols 0 rows 0 の後で動かすと例外
end.
```

迂回: `TCGETS` には決め打ちの設定を返し、大きさの例外は 0 × 0 とみなす。

## A-08 性能・中: コンパイルのキャッシュがプログラム単位で、標準ライブラリを毎回コンパイルする(0.4.0)

同じプログラムの 2 回目は速いが、1 文字変えるだけで、使っている標準ライブラリの単位もすべてコンパイルし直す。普通の計算機では
気付かない差だが、遅い計算機では待ち時間のほとんどになる。puy-a64 の Linux の中では、`calc.pas` の数字を 1 つ変えると、変える
前と同じ約 4 秒。HTTP のクライアントを作るだけのプログラムは、普通の計算機で `calc.pas` の 12 倍(0.126 秒と 0.010 秒)。ほかのターゲットのランタイムを取得する
`puy __fetch` と `puy serve` もこれに当たり、`puy serve` の開始に 167 秒かかった。

```pascal
program A08;
uses Puy.Net.HttpClient;
begin
  WriteLn(1); // 1 回目 0.061 秒、2 回目 0.002 秒。2 に変えると、また 0.061 秒
end.
```

迂回: ない。

## A-09 性能・低: `--compress` した実行ファイルが、起動のたびに全体を展開する(0.4.0)

展開に約 4 億命令。普通の計算機では 1 回 0.066 秒(圧縮しなければ 0.001 秒)だが、puy-a64 の Linux の中では 53 秒かかる。展開した結果は残らない。

```
puy build --compress primes.pas && time ./primes
```

迂回: `--compress` を使わない。

## A-10 書きにくさ・中: 引数のない `puy fmt` が、`.gitignore` にある `build/` の中も整形する(0.4.0)

`build/` に展開した Buildroot の中の、zlib の Delphi 用のソースを読みに行き、文法のエラーを数百行表示した。Puy で読めるファイルなら、
黙って書き換えられる。

```
mkdir -p build bin && echo build/ > .gitignore
printf 'program A;\nbegin\nWriteLn(1);\nend.\n' | tee bin/a.pas > build/a.pas
puy fmt    # formatted build/a.pas
```

迂回: `puy fmt src tests/Arm bin tools` のように、場所を書く。

## A-11 不足・低: 整数の先頭の 0 を数える手段、ビットの並びを反転する手段がない(0.4.0)

`Int64` と `UInt64` に、`CLZ`、`RBIT`、`CNT` に当たるものがない。浮動小数点数の正規化やエミュレーターで何度も使う。
`System.Math` に、丸めが 1 回の積和(FMA)もない。

迂回: 自分で書いた(`src/Arm/Floats.pas`)。

## A-12 書きにくさ・低: 動的配列の引数の既定値に `nil` を書けない(0.4.0)

```pascal
program A12;
procedure P(const Names: TArray<string> = nil); // E0738
begin
  WriteLn(Length(Names));
end;
begin
  P;
end.
```

迂回: 呼ぶ側で空の配列を渡す。

## puy-rv と同じもの(0.3.0 での記録)

- R-01(`case` が上から順の比較): 命令の選択は `if` で書いた。システムコールは回数が少ないので `case` のまま
- R-05(算術右シフトがない): `Sar` を自分で書いた。64 ビットでは、広い型を経由する迂回も使えない
- R-06(バイト列と整数の配列をまとめて変換できない): 実行ファイルをページごとに、触れたときに写す
- R-10(外側のループの `Break` がない。0.4.0 でも残る): ページをまたぐジャンプのために命令ループを 2 重にしたら、抜けた理由を
  覚える変数と、その検査が要った
- R-07(範囲検査の既定の違い): 計算をする単位に `{$R-}{$Q-}` を書いた
- R-11(成果物に要る表示が分からない): A-01 はその続き
