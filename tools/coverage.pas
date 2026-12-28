program Coverage;

// Finds the instructions that Arm.Cpu does not have: runs the first word of each line of a list
// (form | words | ...) once, on registers that point into the memory, and shows the lines whose
// word raises EUnimplemented.
//
//   puy run tools/coverage.pas <list>

{$R-}
{$Q-}

uses
  Arm.Cpu,
  Arm.Memory,
  System.IOUtils,
  System.SysUtils;

begin
  for var Line in TFile.ReadAllLines(ParamStr(1)) do
  begin
    var Parts := Line.Split(['|']);
    var Word_: Int64 := StrToInt64('$' + Parts[1].Trim.Split([' '])[0]);
    var Memory := TGuestMemory.Create;
    Memory.Map($100000, $400000, 7);
    var Cpu := TCpu.Create(Memory);
    for var I := 0 to 30 do
      Cpu.X[I] := $300000;
    Cpu.X[RegSP] := $300000;
    Cpu.PC := $200000;
    Memory.Store32($200000, Word_);
    Memory.Store32($200004, $14000000); // the run ends at this B
    try
      Cpu.Run(1);
    except
      on EUnimplemented do
        WriteLn(Line);
      on EGuestFault do
        Continue; // the instruction is there, and its address is not
    end;
  end;
end.
