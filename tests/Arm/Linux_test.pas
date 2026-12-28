unit Arm.Linux_test;

// Linux with Puy on the whole computer. PUYARM_IMAGE names the image (images/linux.Image by
// default; README.md tells how to get or make it).

interface

implementation

uses
  Arm.Compare,
  Puy.Process,
  Puy.Testing,
  System.IOUtils,
  System.SysUtils;

const
  Prompt = '~ # ';

function Image: string;
begin
  Result := GetEnvironmentVariable('PUYARM_IMAGE');
  if Result = '' then
    Result := 'images/linux.Image';
  if not TFile.Exists(Result) then
    raise Exception.Create(Result + ' is missing: see README.md');
end;

// What the kernel writes when something is wrong with it
procedure ExpectHealthyKernel(const Text: string);
begin
  for var Bad in ['Kernel panic', 'Oops', 'BUG:', 'WARNING:', 'Call trace', 'Unable to handle'] do
    Assert(not Text.Contains(Bad), Bad + ' is in: ' + Text);
end;

// Boots, types a line at the first prompt, and gives all that came up to the next one
function BootAndType(const Line: string; const More: array of string): string;
begin
  var Args: TArray<string> := ['--linux', Image, '--until', Prompt, '--type', Line];
  for var Arg in More do
    Args := Args + [Arg];
  var Output := RunEmulator(Args);
  Result := Output.StdoutText;
  Assert(Output.Status.Code = 0, Result + Output.StderrText);
  ExpectHealthyKernel(Result);
end;

procedure Expect(const Text: string; const Parts: TArray<string>);
begin
  for var Part in Parts do
    Assert(Text.Contains(Part), Part + ' is not in: ' + Text);
end;

[Test]
procedure BootsToAShell;
begin
  Expect(
    BootAndType('uname -m; cat /proc/interrupts; echo $((6 * 7))', []),
    ['Linux version', 'aarch64'#13#10, 'arch_timer', 'ttyS0', #10'42'#13#10]
  );
end;

[Test]
procedure RunsPuy;
begin
  Expect(
    BootAndType('puy run hello.pas; puy run calc.pas; puy run life.pas', []),
    [#10'Hello'#13#10, '385 144 55.000', '42 puy 1.41', #10'....#.....'#13#10]
  );
end;

[Test]
procedure BuildsWithPuy;
begin
  Expect(
    BootAndType(
      'puy build primes.pas && ./primes | tail -n 1; ' +
          'cd greeting; puy test; puy build && dist/linux-arm64/greeting Puy; cd',
      []
    ),
    ['built `primes`', #10'17 primes'#13#10, '1 ok; 0 failed', #10'Hello, Puy!'#13#10]
  );
end;

[Test]
procedure EditsWithVi;
begin
  // The commands of vi as arguments; tests/web/linux.mjs types into it
  Expect(
    BootAndType(
      'printf "program N;\nbegin\n  WriteLn(42);\nend.\n" > n.pas; ' +
          'vi -c "%s/42/43/" -c wq n.pas; puy run n.pas; echo "log: $(dmesg | wc -l)"; dmesg',
      []
    ),
    ['43'#13#10, 'log: ']
  );
end;

[Test]
procedure GoesOnFromASnapshot;
begin
  const Snapshot = 'build/tests/snapshot.zst';
  BootAndType('X=kept', ['--save', Snapshot, '--instruction-clock', '10']);
  // The prompt is there already
  var Output := TCommand.Create(Emulator)
      .Args(['--linux', '--resume', Snapshot])
      .Input('echo $X; puy run hello.pas; poweroff'#10)
      .Output(False);
  Assert(Output.Status.Code = 0, Output.StderrText);
  ExpectHealthyKernel(Output.StdoutText);
  Expect(Output.StdoutText, [#10'kept'#13#10, #10'Hello'#13#10, 'reboot: Power down']);
end;

[Test]
procedure Reboots;
begin
  // Until the prompt of the second boot
  Expect(
    BootAndType('reboot -f', []),
    ['reboot: Restarting system', 'Restarting system'#13#10'[    0.000000]']
  );
end;

end.
