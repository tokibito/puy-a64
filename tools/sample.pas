program Sample;

// Where the computer spends its time while a command runs in Linux: writes the address of the
// current instruction every 997 instructions.
//
//   sample.pas <image> <list> <command>

uses
  Arm.Boot,
  Arm.Machine,
  System.IOUtils,
  System.SysUtils;

const
  Prompt = '# ';

begin
  var Machine := TMachine.Create(256 * 1024 * 1024);
  Machine.Devices.UseInstructionClock(10);
  BootKernel(Machine, TFile.ReadAllBytes(ParamStr(1)), '');
  var Prompts := 0;
  var Shown := '';
  var List := TStringBuilder.Create;
  while (Machine.State = TMachineState.Running) and (Prompts < 2) do
  begin
    if Prompts = 0 then
      Machine.RunFor(20000)
    else
      Machine.RunFor(997);
    if Prompts = 1 then
      List.Append(Format('%.16x', [Machine.PC])).Append(#10);
    Shown := Shown + TEncoding.UTF8.GetString(Machine.Devices.TakeOutput);
    if not Machine.Waiting then
      Continue;
    if not Shown.EndsWith(Prompt) then
    begin
      Machine.Devices.SkipTime(Machine.Devices.MicrosecondsToTimer);
      Continue;
    end;
    Inc(Prompts);
    Shown := '';
    var Bytes := TEncoding.UTF8.GetBytes(ParamStr(3) + #10);
    if Prompts = 1 then
      Machine.Devices.Receive(Bytes, Length(Bytes));
  end;
  TFile.WriteAllText(ParamStr(2), List.ToString);
end.
