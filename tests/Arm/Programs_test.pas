unit Arm.Programs_test;

// Static programs from gcc, and what puy-arm refuses.

interface

implementation

uses
  Arm.Compare,
  Puy.Testing,
  System.IOUtils,
  System.SysUtils;

[Test]
procedure HelloFromC;
begin
  CheckSame([Programs + 'hello', 'a', 'b c']);
  // The C library handles long texts in another way
  for var Count in [1, 16, 31, 64, 100, 300, 1100] do
  begin
    var Long := StringOfChar('/', Count);
    CheckSame([TPath.GetFullPath(Programs) + Long + 'hello', Long]);
  end;
end;

[Test]
procedure ControlFlowArithmeticAndMemory;
begin
  CheckSame([Programs + 'compute', 'one', 'two']);
end;

[Test]
procedure ThreadsFutexesAndPipes;
begin
  CheckSame([Programs + 'threads']);
end;

[Test]
procedure WritesOnlyBelowTheAllowedDirectories;
begin
  var Outside := '/tmp/puy-arm-outside-' + IntToStr(Random(1000000000));
  var Inside := 'build/tests/written';
  var Output := RunEmulator([Programs + 'files', Inside, Outside, 'build/../../outside']);
  Assert(Output.StdoutText = 'written'#10'refused'#10'refused'#10, Output.StdoutText);
  Assert(TFile.ReadAllText(Inside) = 'text');
  Assert(not TFile.Exists(Outside));
end;

[Test]
procedure FilesDirectoriesAndLinks;
begin
  var Folder := 'build/tests/links';
  if TDirectory.Exists(Folder) then
    TDirectory.Delete(Folder, True);
  TDirectory.CreateDirectory(Folder + '/inner');
  TFile.WriteAllText(Folder + '/file', 'text');
  TFile.SetPermissions(
    Folder + '/file',
    [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerExecute, TFilePermission.fpGroupRead]
  );
  TFile.CreateHardLink(Folder + '/hard', Folder + '/file');
  TFile.CreateSymLink(Folder + '/soft', 'file');
  TFile.CreateSymLink(Folder + '/folder', 'inner');
  TFile.CreateSymLink(Folder + '/dangling', 'nothing');
  var Args: TArray<string> := [Programs + 'stat', Folder];
  for var Name in ['inner', 'file', 'hard', 'soft', 'folder', 'dangling', 'missing'] do
    Args := Args + [Folder + '/' + Name];
  CheckSame(Args);
end;

[Test]
procedure Terminal;
begin
  // A terminal has no size until somebody sets it
  for var Before in ['stty cols 0 rows 0; ', 'stty cols 100 rows 30; '] do
  begin
    var Expected := RunInTerminal(Before + 'qemu-aarch64-static ' + Programs + 'stat');
    Assert(Expected.Contains('terminal 1: '), Expected);
    var Actual := RunInTerminal(Before + Emulator + ' ' + Programs + 'stat');
    Assert(Actual = Expected, Actual);
  end;
end;

[Test]
procedure StopsAtWhatItDoesNotHave;
begin
  var Output := RunEmulator([Programs + 'unknown']);
  Assert(Output.Status.Code = 125);
  Assert(Output.StderrText.Contains('unimplemented instruction 0x5E282820'), Output.StderrText);
  Assert(Output.StderrText.Contains('pc 0x4'), Output.StderrText);
  Output := RunEmulator([Programs + 'unknown', 'call']);
  Assert(Output.Status.Code = 125);
  Assert(Output.StderrText.Contains('system call 1000'), Output.StderrText);
end;

end.
