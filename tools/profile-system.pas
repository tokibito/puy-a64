program ProfileSystem;

// Counts the operations of the instruction loop while Linux boots and Puy runs on it, writes
// src/Arm/System.weights, and lists the instructions that most often take the general code.
//
//   profile-system.pas <image> <list> [command...]    each command is typed at a prompt
//
// The list has a line for each word: the count and the word. scripts/tune-loop.sh prepares the loop.

uses
  Arm.Boot,
  Arm.Machine,
  System.Generics.Collections,
  System.IOUtils,
  System.SysUtils;

const
  Prompt = '# ';

begin
  SetLength(OpCounts, 256);
  SetLength(OtherCounts, 3);
  SlowWords := TDictionary<Int64, Int64>.Create;
  var Machine := TMachine.Create(256 * 1024 * 1024);
  Machine.Devices.UseInstructionClock(10);
  BootKernel(Machine, TFile.ReadAllBytes(ParamStr(1)), '');
  var Next := 3;
  var Shown := '';
  while Machine.State = TMachineState.Running do
  begin
    Machine.RunFor(50000);
    Shown := Shown + TEncoding.UTF8.GetString(Machine.Devices.TakeOutput);
    if Machine.Waiting and Shown.EndsWith(Prompt) then
    begin
      WriteLn(Shown);
      WriteLn('[', Machine.InstructionCount, ' instructions]');
      Shown := '';
      if Next > ParamCount then
        Break;
      var Bytes := TEncoding.UTF8.GetBytes(ParamStr(Next) + #10);
      Machine.Devices.Receive(Bytes, Length(Bytes));
      Inc(Next);
    end
    else if Machine.Waiting then
      Machine.Devices.SkipTime(Machine.Devices.MicrosecondsToTimer);
  end;
  WriteLn(Shown);
  WriteLn(
    Format(
      '%d instructions, %d starts of the loop, %d misses, %d exceptions',
      [Machine.InstructionCount, OtherCounts[0], OtherCounts[1], OtherCounts[2]]
    )
  );

  var Names := OperationNames.Split([' ']);
  var Text := '';
  for var Used := 0 to High(Names) do
  begin
    var Best := 0;
    for var I := 0 to High(Names) do
      if OpCounts[I] > OpCounts[Best] then
        Best := I;
    Text := Text + Names[Best] + ' ' + IntToStr(OpCounts[Best]) + #10;
    OpCounts[Best] := -1;
  end;
  TFile.WriteAllText('src/Arm/System.weights', Text);
  var List := TStringBuilder.Create;
  for var Pair in SlowWords do
    List.Append(Pair.Value).Append(' ').Append(Format('%.8x', [Pair.Key])).Append(#10);
  TFile.WriteAllText(ParamStr(2), List.ToString);
end.
