unit Arm.Linux;

// The command line of the whole computer: puy-a64 --linux <kernel> [options], natively and in the
// browser.

interface

// Arguments: those after --linux
procedure RunLinux(const Arguments: TArray<string>);

implementation

uses
  Arm.Boot,
  Arm.Machine,
  Arm.Session,
  Arm.Snapshot,
  Puy.CommandLine,
  Puy.Console,
  Puy.Net.HttpClient,
  System.Diagnostics,
  System.IOUtils,
  System.SysUtils;

type
  [Help('An arm64 computer that runs Linux. In a terminal, Ctrl+A x quits.')]
  TOptions = record
    [Positional, Help('The kernel: an arm64 Image, as it is or compressed with Zstandard.')]
    Kernel: string;
    [Short('m'), Help('The RAM in MiB, a power of 2 (default: 256).'), ValueName('MIB')]
    Memory: Integer;
    [Help('Arguments for the kernel.'), ValueName('TEXT')]
    Append: string;
    [Short('r'), Help('Go on from a snapshot instead of booting a kernel.'), ValueName('FILE')]
    Resume: string;
    [Help('Write a snapshot when the run ends with --until.'), ValueName('FILE')]
    Save: string;
    [Help('End the run when the guest has written this text.'), ValueName('TEXT')]
    Until_: string;
    [
      Help('Type this and Enter when the guest has written that text; the run ends the next time.'),
      ValueName('TEXT')
    ]
    Type_: string;
    [Help('End the run after this many instructions.'), ValueName('N')]
    MaxInstructions: Int64;
    [
      Help('Let the time of the guest follow its instructions, N for each microsecond.'),
      ValueName('N')
    ]
    InstructionClock: Integer;
    [Help('Write the instructions, the time and the speed to standard error at the end.')]
    Stats: Boolean;
  end;

function LoadFile(const Name: string): TBytes;
begin
  if Name.StartsWith('http://') or Name.StartsWith('https://') then
  begin
    var Response := THTTPClient.Create.Get(Name);
    if Response.StatusCode <> 200 then
      raise Exception.Create(Format('%s: status %d', [Name, Response.StatusCode]));
    Exit(Response.ContentAsBytes);
  end;
  Result := TFile.ReadAllBytes(Name);
end;

function StartMachine(const Options: TOptions; out Console: TBytes): TMachine;
begin
  Console := nil;
  if Options.Resume <> '' then
    Exit(LoadSnapshot(LoadFile(Options.Resume), Console));
  Result := TMachine.Create(Options.Memory * 1024 * 1024);
  if Options.InstructionClock > 0 then
    Result.Devices.UseInstructionClock(Options.InstructionClock);
  BootKernel(Result, LoadFile(Options.Kernel), Options.Append);
end;

procedure RunLinux(const Arguments: TArray<string>);
begin
  var Defaults := Default(TOptions);
  Defaults.Memory := 256;
  var Options := TCommandLine.Parse<TOptions>(Arguments, Defaults);
  if (Options.Kernel = '') and (Options.Resume = '') then
  begin
    WriteLn(
      ErrOutput,
      'puy-a64: name a kernel or a snapshot (--resume); see puy-a64 --linux --help'
    );
    Halt(2);
  end;
  while True do
  begin
    var Console: TBytes;
    var Machine := StartMachine(Options, Console);
    var Session := TSession.Create(Machine);
    if Console <> nil then
      Session.Write(Console);
    if Options.Until_ <> '' then
      Session.StopAtText(Options.Until_, Options.Type_);
    var First := Machine.InstructionCount;
    var Watch := TStopwatch.StartNew;
    if TConsole.IsTerminal(TStandardStream.Input) then
    begin
      // The guest gets each key at once, Ctrl+C too, and echoes it itself
      Session.UseEscape;
      TConsole.WithRawMode(
        procedure
        begin
          Session.Run(Options.MaxInstructions);
        end,
        [TRawModeOption.CtrlCAsByte]
      );
    end
    else
      Session.Run(Options.MaxInstructions);
    if Options.Stats then
    begin
      var Count := Machine.InstructionCount - First;
      var Milliseconds := Watch.ElapsedMilliseconds + 1;
      if Machine.UnknownCount > 0 then
        WriteLn(
          ErrOutput,
          Format(
            'puy-a64: programs met %d instructions that are not there; the last: %s',
            [Machine.UnknownCount, Machine.LastUnknown]
          )
        );
      WriteLn(
        ErrOutput,
        Format(
          'puy-a64: %d instructions, %d ms, %.2f million/s',
          [Count, Milliseconds, Count / Milliseconds / 1000]
        )
      );
    end;
    if (Options.Save <> '') and Session.StopTextSeen then
      TFile.WriteAllBytes(Options.Save, SaveSnapshot(Machine, Session.Tail));
    case Machine.State of
      TMachineState.Rebooting:
      begin
        // From the kernel, or from the snapshot when there is no kernel
        if Options.Kernel <> '' then
          Options.Resume := '';
        Options.Type_ := '';
      end;
      TMachineState.Failed:
      begin
        WriteLn(ErrOutput, 'puy-a64: ', Machine.Failure);
        Halt(1);
      end;
    else
      Break;
    end;
  end;
end;

end.
