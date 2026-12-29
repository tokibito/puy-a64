program PuyA64;

// The command line of puy-a64: puy-a64 [--stats] <program> [args...] runs a program, and
// puy-a64 --linux <kernel> [options] a whole computer (Arm.Linux)

uses
  Arm.Cpu,
  Arm.Elf,
  Arm.Files,
  Arm.Linux,
  Arm.Memory,
  Arm.Process,
  Puy.Net.HttpClient,
  Puy.OS,
  Puy.Platform,
  Puy.Zstd,
  System.Diagnostics,
  System.IOUtils,
  System.SysUtils;

const
  Usage =
      'usage: puy-a64 [--stats] <arm64 program> [arguments...]'#10'       puy-a64 --linux <kernel image> [options]';

function IsProgram(const Path: string): Boolean;
begin
  if not TFile.Exists(Path) then
    Exit(False);
  var Bytes: TBytes := nil;
  SetLength(Bytes, 20);
  try
    var Stream := TFile.OpenRead(Path);
    var Count := Stream.Read(Bytes, 0, 20);
    Stream.Close;
    Result := IsArm64Elf(Bytes, Count);
  except
    on Exception do
      Result := False;
  end;
end;

// The program: a path, or a name that PATH has as an arm64 executable (it may have others of the
// same name for this computer)
function FindProgram(const Name: string): string;
begin
  if Name.Contains('/') then
    Exit(Name);
  for var Dir in GetEnvironmentVariable('PATH').Split([':']) do
    if (Dir <> '') and IsProgram(TPath.Combine(Dir, Name)) then
      Exit(TPath.Combine(Dir, Name));
  Result := '';
end;

var
  Files: TGuestFiles;
  Path: string;
  Args: TArray<string>;
  Environment: TArray<string>;
  Stats: Boolean;

// In the browser there are no files and no environment. The arguments are the URL of the arm64
// `puy`, compressed with Zstandard, and the source code to run.
procedure PrepareBrowser;
begin
  var Response := THTTPClient.Create.Get(ParamStr(1));
  if Response.StatusCode <> 200 then
    raise Exception.Create(Format('%s: status %d', [ParamStr(1), Response.StatusCode]));
  var Image: TBytes;
  ZstdDecompress(Response.ContentAsBytes, Image);
  var Memory := TMemoryFiles.Create('/work');
  Path := '/bin/puy';
  Memory.Add(Path, Image);
  Memory.Add('/work/main.pas', TEncoding.UTF8.GetBytes(ParamStr(2)));
  Memory.AddDirectory('/tmp');
  Files := Memory;
  Args := ['puy', 'run', 'main.pas'];
  Environment := ['PATH=/bin', 'HOME=/tmp', 'PUY_HOME=/tmp/home'];
  Stats := True;
end;

procedure PrepareNative;
begin
  var First := 1;
  if (ParamCount >= 1) and (ParamStr(1) = '--stats') then
  begin
    Stats := True;
    First := 2;
  end;
  if (ParamCount < First) or ParamStr(First).StartsWith('-') then
  begin
    WriteLn(ErrOutput, Usage);
    Halt(2);
  end;
  Path := FindProgram(ParamStr(First));
  if Path = '' then
  begin
    WriteLn(ErrOutput, 'puy-a64: no arm64 executable named ', ParamStr(First), ' in PATH');
    Halt(127);
  end;
  for var I := First to ParamCount do
    Args := Args + [ParamStr(I)];

  // The guest writes only to the working directory and to this one (DECISIONS.md D-05)
  var Temporary := TPath.Combine(TPath.GetTempPath, 'puy-a64-' + IntToStr(GetCurrentUser.UserId));
  TDirectory.CreateDirectory(Temporary);
  Files := THostFiles.Create([TDirectory.GetCurrentDirectory, Temporary]);
  for var V in GetEnvironmentVariables do
    if (V.Name <> 'PUY_HOME') and (V.Name <> 'TMPDIR') then
      Environment := Environment + [V.Name + '=' + V.Value];
  Environment := Environment + ['PUY_HOME=' + Temporary + '/home', 'TMPDIR=' + Temporary];
end;

begin
  if (ParamCount >= 1) and (ParamStr(1) = '--linux') then
  begin
    var Rest: TArray<string> := nil;
    for var I := 2 to ParamCount do
      Rest := Rest + [ParamStr(I)];
    RunLinux(Rest);
    Exit;
  end;
  var Watch := TStopwatch.StartNew;
  var Code := 0;
  var Process: TGuestProcess := nil;
  try
    if TCapabilities.Has(TCapability.FileSystem) then
      PrepareNative
    else
      PrepareBrowser;
    Process := TGuestProcess.Create(Files, Path, Args, Environment);
    Code := Process.Run;
  except
    on E: Exception do
    begin
      if Process = nil then
        WriteLn(ErrOutput, 'puy-a64: ', E.Message)
      else
        WriteLn(ErrOutput, 'puy-a64: ', Process.Location, ': ', E.Message);
      Code := 125;
    end;
  end;
  if Stats and (Process <> nil) then
  begin
    var Milliseconds := Watch.ElapsedMilliseconds + 1;
    WriteLn(
      ErrOutput,
      Format(
        'puy-a64: %d instructions, %d ms, %.2f million/s, %d system calls, %d pages',
        [
          Process.Instructions,
          Milliseconds,
          Process.Instructions / Milliseconds / 1000,
          Length(Process.UsedCalls),
          Process.Memory.TouchedPages
        ]
      )
    );
  end;
  Halt(Code);
end.
