unit Arm.Machine_test;

// The whole computer without an operating system: tests/programs/bare.c does things with the MMU,
// the exceptions, the interrupts and the instructions that copy memory, and prints what it sees.
// The machine `virt` of qemu must print the same.

interface

implementation

uses
  Arm.Compare,
  Puy.Process,
  Puy.Testing,
  System.SysUtils;

[Test]
procedure SameAsQemu;
begin
  var Actual := RunEmulator(['--linux', Programs + 'bare.Image']);
  var Expected := TCommand.Create('qemu-system-aarch64')
      .Args([
        '-M',
        'virt,gic-version=2',
        '-cpu',
        'max',
        '-m',
        '256',
        '-nographic',
        '-monitor',
        'none',
        '-kernel',
        Programs + 'bare.Image'
      ])
      .Output;
  Assert(Actual.StdoutText.EndsWith('end'#13#10), Actual.StdoutText + Actual.StderrText);
  Assert(Actual.StdoutText = Expected.StdoutText, Actual.StdoutText);
end;

end.
