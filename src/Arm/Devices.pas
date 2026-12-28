unit Arm.Devices;

// The devices of the computer: a GICv2, the generic timer, a 16550 UART and a clock that knows the
// date. Written from the specifications (Arm Generic Interrupt Controller Architecture version
// 2.0; the generic timer in the Arm Architecture Reference Manual; the data sheet of the 16550) and
// from what the drivers of the Linux kernel ask of them.

{$R-}
{$Q-}

interface

uses
  Arm.SystemMemory,
  System.Diagnostics,
  System.SysUtils;

const
  DistributorBase = $08000000;
  InterfaceBase = $08010000;
  UartBase = $09000000;
  RtcBase = $09010000;

  // The numbers of the interrupts: PPIs from 16 on, SPIs from 32 on
  VirtualTimerInterrupt = 27;
  PhysicalTimerInterrupt = 30;
  UartInterrupt = 33;

  // The counter of the generic timer counts microseconds
  CounterFrequency = 1000000;

type
  // One of the timers of the CPU; it fires once the counter reaches Compare
  TTimer = record
    // The bits of CNTx_CTL_EL0: 1 enables, 2 masks
    Control: Integer;
    Compare: Int64;
  end;

  TDevices = class(TBus)
  private
    // The GIC. SGIs are pending until acknowledged; the others follow their line
    FDistributorOn: Boolean;
    FInterfaceOn: Boolean;
    FMask: Integer;
    FEnabled: Int64;
    FLatched: Int64;
    FActive: Int64;
    FPriorities: TBytes;
    FTargets: TBytes;
    FSettings: TArray<Integer>;

    // The UART
    FRx: TArray<Byte>;
    FRxHead: Integer;
    FRxTail: Integer;
    FTx: TBytes;
    FTxCount: Integer;
    FIer: Integer;
    FLcr: Integer;
    FMcr: Integer;
    FFcr: Integer;
    FScr: Integer;
    FDivisor: Integer;
    FThrePending: Boolean;

    // The counter = the clock (FCountTime: the instructions div FCountTime) + FTimeBase
    FTimeBase: Int64;
    FCountTime: Int64;
    FInstructions: Int64;
    FClock: TStopwatch;
    FRtcHigh: Int64;

    function IsDue(const Timer: TTimer): Boolean;
    function UntilDue(const Timer: TTimer): Int64;
    function Lines: Int64;
    function Best: Integer;
    function ReadDistributor(Offset: Integer): Int64;
    procedure WriteDistributor(Offset, Size: Integer; Value: Int64);
    function ReadInterface(Offset: Integer): Int64;
    procedure WriteInterface(Offset: Integer; Value: Int64);
    function UartWantsInterrupt: Boolean;
    function UartRead(Reg: Integer): Integer;
    procedure UartWrite(Reg, Value: Integer);
  public
    Virtual_: TTimer;
    Physical: TTimer;

    constructor Create;
    function Read(Address: Int64; Size: Integer; out Value: Int64): Boolean; override;
    function Write(Address: Int64; Size: Integer; Value: Int64): Boolean; override;

    // Whether the CPU has an interrupt to take
    function InterruptLine: Boolean;
    // The instructions run so far, for the instruction clock
    procedure Advance(Instructions: Int64);

    function Time: Int64;
    procedure UseInstructionClock(InstructionsPerMicrosecond: Integer);
    function HasInstructionClock: Boolean;
    // The microseconds until a timer is due
    function MicrosecondsToTimer: Int64;
    // Moves the instruction clock on
    procedure SkipTime(Microseconds: Int64);

    // The bytes that did not fit are lost, as on a real line
    procedure Receive(const Bytes: TBytes; Count: Integer);
    function TakeOutput: TBytes;

    // For the snapshots
    function SaveState: TArray<Int64>;
    procedure RestoreState(const S: TArray<Int64>);
  end;

implementation

uses
  Puy.Time;

const
  RxSize = 65536;
  InterruptCount = 64;
  NoInterrupt = 1023;
  // The length of what SaveState gives
  StateSize = 40 + InterruptCount;

var
  // The ticks of TStopwatch in a microsecond
  ClockTicks: Int64;

constructor TDevices.Create;
begin
  inherited Create;
  SetLength(FPriorities, InterruptCount);
  SetLength(FTargets, InterruptCount);
  SetLength(FSettings, InterruptCount div 16);
  SetLength(FRx, RxSize);
  SetLength(FTx, 256);
  FClock := TStopwatch.StartNew;
end;

{ The bus }

function TDevices.Read(Address: Int64; Size: Integer; out Value: Int64): Boolean;
begin
  Result := True;
  Value := 0;
  var Offset := Integer(Address and $FFFF);
  if (Address >= UartBase) and (Address < UartBase + 8) then
    Value := UartRead(Offset)
  else if (Address >= DistributorBase) and (Address < DistributorBase + $1000) then
  begin
    Value := ReadDistributor(Offset and -4) shr ((Offset and 3) shl 3);
    if Size < 4 then
      Value := Value and ((1 shl (Size * 8)) - 1);
  end
  else if (Address >= InterfaceBase) and (Address < InterfaceBase + $2000) then
    Value := ReadInterface(Offset)
  else if (Address >= RtcBase) and (Address < RtcBase + $1000) then
  begin
    // A goldfish RTC: reading the lower half of the nanoseconds keeps the upper one
    if Offset and $FFF = 0 then
    begin
      var Nanoseconds := TInstant.Now.ToUnixNanos;
      Value := Nanoseconds and $FFFFFFFF;
      FRtcHigh := Nanoseconds shr 32;
    end
    else if Offset and $FFF = 4 then
      Value := FRtcHigh;
  end
  else
    Result := False;
end;

function TDevices.Write(Address: Int64; Size: Integer; Value: Int64): Boolean;
begin
  Result := True;
  var Offset := Integer(Address and $FFFF);
  if (Address >= UartBase) and (Address < UartBase + 8) then
    UartWrite(Offset, Integer(Value and 255))
  else if (Address >= DistributorBase) and (Address < DistributorBase + $1000) then
    WriteDistributor(Offset, Size, Value)
  else if (Address >= InterfaceBase) and (Address < InterfaceBase + $2000) then
    WriteInterface(Offset, Value)
  else
    // Setting the clock and its alarm does nothing
    Result := (Address >= RtcBase) and (Address < RtcBase + $1000);
end;

{ The GIC }

function Bit(Number: Integer): Int64;
begin
  Result := Int64(1) shl Number;
end;

// The interrupts whose lines are up
function TDevices.Lines: Int64;
begin
  Result := 0;
  if IsDue(Virtual_) then
    Result := Bit(VirtualTimerInterrupt);
  if IsDue(Physical) then
    Result := Result or Bit(PhysicalTimerInterrupt);
  if UartWantsInterrupt then
    Result := Result or Bit(UartInterrupt);
end;

// The interrupt to take now, or NoInterrupt
function TDevices.Best: Integer;
begin
  Result := NoInterrupt;
  if not FDistributorOn or not FInterfaceOn then
    Exit;
  var Ready := (Lines or FLatched) and FEnabled and not FActive;
  if Ready = 0 then
    Exit;
  // Only one more urgent than those in service
  var Limit := FMask;
  if FActive <> 0 then
    for var I := 0 to InterruptCount - 1 do
      if (FActive and Bit(I) <> 0) and (FPriorities[I] < Limit) then
        Limit := FPriorities[I];
  for var I := 0 to InterruptCount - 1 do
    if (Ready and Bit(I) <> 0) and (FPriorities[I] < Limit) then
    begin
      Limit := FPriorities[I];
      Result := I;
    end;
end;

function TDevices.InterruptLine: Boolean;
begin
  Result := Best <> NoInterrupt;
end;

function TDevices.ReadDistributor(Offset: Integer): Int64;
begin
  Result := 0;
  // The registers with one bit for each interrupt
  var Shift := (Offset and 4) shl 3;
  if (Offset >= $100) and (Offset < $400) and (Offset and $78 = 0) then
  begin
    case Offset and $380 of
      $100, $180:
        Result := FEnabled;
      $200, $280:
        Result := Lines or FLatched;
      $300, $380:
        Result := FActive;
    end;
    Exit((Result shr Shift) and $FFFFFFFF);
  end;
  if (Offset >= $400) and (Offset < $400 + InterruptCount) then
    for var I := 3 downto 0 do
      Result := (Result shl 8) or FPriorities[Offset - $400 + I]
  else if (Offset >= $800) and (Offset < $820) then
    // Those of the CPU itself: always this one
    Result := $01010101
  else if (Offset >= $820) and (Offset < $800 + InterruptCount) then
    for var I := 3 downto 0 do
      Result := (Result shl 8) or FTargets[Offset - $800 + I]
  else if (Offset >= $C00) and (Offset < $C00 + InterruptCount div 4) then
    Result := FSettings[(Offset - $C00) div 4] and $FFFFFFFF
  else if Offset = 0 then
    Result := Ord(FDistributorOn)
  else if Offset = 4 then
    Result := InterruptCount div 32 - 1
  else if Offset = 8 then
    Result := $43B
  else if Offset = $FE8 then
    Result := $2B; // version 2
end;

procedure TDevices.WriteDistributor(Offset, Size: Integer; Value: Int64);
begin
  if (Offset >= $400) and (Offset < $400 + InterruptCount) then
  begin
    for var I := 0 to Size - 1 do
      FPriorities[Offset - $400 + I] := Byte(Value shr (I * 8));
    Exit;
  end;
  if (Offset >= $820) and (Offset < $800 + InterruptCount) then
  begin
    for var I := 0 to Size - 1 do
      FTargets[Offset - $800 + I] := Byte(Value shr (I * 8));
    Exit;
  end;
  var Bits := (Value and $FFFFFFFF) shl ((Offset and 4) shl 3);
  if (Offset >= $100) and (Offset < $400) and (Offset and $78 = 0) then
    case Offset and $380 of
      $100:
        FEnabled := FEnabled or Bits;
      $180:
        FEnabled := FEnabled and not Bits;
      $200:
        FLatched := FLatched or Bits;
      $280:
        FLatched := FLatched and not Bits;
      $300:
        FActive := FActive or Bits;
      $380:
        FActive := FActive and not Bits;
    end
  else if (Offset >= $C00) and (Offset < $C00 + InterruptCount div 4) then
    FSettings[(Offset - $C00) div 4] := Integer(Value)
  else if Offset = 0 then
    FDistributorOn := Value and 3 <> 0
  else if Offset = $F00 then
  begin
    // SGIR: to the CPUs of the list, all others, or this one
    var Filter := (Value shr 24) and 3;
    if ((Filter = 0) and ((Value shr 16) and 1 <> 0)) or (Filter = 2) then
      FLatched := FLatched or Bit(Integer(Value and 15));
  end;
end;

function TDevices.ReadInterface(Offset: Integer): Int64;
begin
  Result := 0;
  case Offset of
    $0:
      Result := Ord(FInterfaceOn);
    $4:
      Result := FMask;
    $C:
    begin
      // IAR: takes the interrupt
      Result := Best;
      if Result <> NoInterrupt then
      begin
        FActive := FActive or Bit(Integer(Result));
        FLatched := FLatched and not Bit(Integer(Result));
      end;
    end;
    $14:
    begin
      Result := 255;
      for var I := 0 to InterruptCount - 1 do
        if (FActive and Bit(I) <> 0) and (FPriorities[I] < Result) then
          Result := FPriorities[I];
    end;
    $18:
      Result := Best;
    $FC:
      Result := $0202143B;
  end;
end;

procedure TDevices.WriteInterface(Offset: Integer; Value: Int64);
begin
  case Offset of
    $0:
      FInterfaceOn := Value and 3 <> 0;
    $4:
      FMask := Integer(Value and 255);
    $10, $1000:
      // EOIR, DIR
      if Value and 1023 < InterruptCount then
        FActive := FActive and not Bit(Integer(Value and 1023));
  end;
end;

{ The time }

function TDevices.Time: Int64;
begin
  if FCountTime > 0 then
    Result := FTimeBase + FInstructions div FCountTime
  else
    Result := FTimeBase + FClock.ElapsedTicks div ClockTicks;
end;

procedure TDevices.Advance(Instructions: Int64);
begin
  FInstructions := Instructions;
end;

procedure TDevices.UseInstructionClock(InstructionsPerMicrosecond: Integer);
begin
  FCountTime := InstructionsPerMicrosecond;
end;

function TDevices.HasInstructionClock: Boolean;
begin
  Result := FCountTime > 0;
end;

function TDevices.IsDue(const Timer: TTimer): Boolean;
begin
  Result := (Timer.Control and 3 = 1) and (Time >= Timer.Compare);
end;

function TDevices.UntilDue(const Timer: TTimer): Int64;
begin
  if Timer.Control and 3 <> 1 then
    Exit(High(Int64));
  Result := Timer.Compare - Time;
  if Result < 0 then
    Result := 0;
end;

function TDevices.MicrosecondsToTimer: Int64;
begin
  Result := UntilDue(Virtual_);
  var Other := UntilDue(Physical);
  if Other < Result then
    Result := Other;
end;

procedure TDevices.SkipTime(Microseconds: Int64);
begin
  FTimeBase := FTimeBase + Microseconds;
end;

{ The UART }

function TDevices.UartWantsInterrupt: Boolean;
begin
  Result := ((FIer and 1 <> 0) and (FRxHead <> FRxTail)) or ((FIer and 2 <> 0) and FThrePending);
end;

function TDevices.UartRead(Reg: Integer): Integer;
begin
  Result := 0;
  var Dlab := FLcr and $80 <> 0;
  case Reg of
    0:
      if Dlab then
        Result := FDivisor and 255
      else if FRxHead <> FRxTail then
      begin
        Result := FRx[FRxHead];
        FRxHead := (FRxHead + 1) mod RxSize;
      end;
    1:
      if Dlab then
        Result := FDivisor shr 8
      else
        Result := FIer;
    2:
    begin
      if (FIer and 1 <> 0) and (FRxHead <> FRxTail) then
        Result := 4
      else if (FIer and 2 <> 0) and FThrePending then
      begin
        Result := 2;
        FThrePending := False;
      end
      else
        Result := 1;
      if FFcr and 1 <> 0 then
        Result := Result or $C0;
    end;
    3:
      Result := FLcr;
    4:
      Result := FMcr;
    5:
    begin
      // The transmitter is always empty
      Result := $60;
      if FRxHead <> FRxTail then
        Result := Result or 1;
    end;
    6:
      if FMcr and $10 <> 0 then
        // Loopback: the outputs of the modem control come back as its inputs
        Result := ((FMcr and 1) shl 5) or ((FMcr and 2) shl 3) or ((FMcr and $C) shl 4)
      else
        Result := $B0; // carrier, data set ready, clear to send
    7:
      Result := FScr;
  end;
end;

procedure TDevices.UartWrite(Reg, Value: Integer);
begin
  var Dlab := FLcr and $80 <> 0;
  case Reg of
    0:
      if Dlab then
        FDivisor := (FDivisor and $FF00) or Value
      else
      begin
        if FTxCount = Length(FTx) then
          SetLength(FTx, FTxCount * 2);
        FTx[FTxCount] := Value;
        Inc(FTxCount);
        FThrePending := True;
      end;
    1:
      if Dlab then
        FDivisor := (FDivisor and 255) or (Value shl 8)
      else
      begin
        if (Value and 2 <> 0) and (FIer and 2 = 0) then
          FThrePending := True;
        FIer := Value and 15;
      end;
    2:
    begin
      FFcr := Value;
      if Value and 2 <> 0 then
        FRxHead := FRxTail;
    end;
    3:
      FLcr := Value;
    4:
      FMcr := Value and 31;
    7:
      FScr := Value;
  end;
end;

procedure TDevices.Receive(const Bytes: TBytes; Count: Integer);
begin
  for var I := 0 to Count - 1 do
  begin
    var Next := (FRxTail + 1) mod RxSize;
    if Next = FRxHead then
      Exit; // full: lost, as with a real line
    FRx[FRxTail] := Bytes[I];
    FRxTail := Next;
  end;
end;

function TDevices.TakeOutput: TBytes;
begin
  if FTxCount = 0 then
    Exit(nil);
  Result := Copy(FTx, 0, FTxCount);
  FTxCount := 0;
end;

{ The snapshots }

function TDevices.SaveState: TArray<Int64>;
begin
  Result := nil;
  SetLength(Result, StateSize);
  Result[0] := Ord(FDistributorOn);
  Result[1] := Ord(FInterfaceOn);
  Result[2] := FMask;
  Result[3] := FEnabled;
  Result[4] := FLatched;
  Result[5] := FActive;
  Result[6] := FIer;
  Result[7] := FLcr;
  Result[8] := FMcr;
  Result[9] := FFcr;
  Result[10] := FScr;
  Result[11] := FDivisor;
  Result[12] := Ord(FThrePending);
  Result[13] := Time;
  Result[14] := Virtual_.Control;
  Result[15] := Virtual_.Compare;
  Result[16] := Physical.Control;
  Result[17] := Physical.Compare;
  for var I := 0 to High(FSettings) do
    Result[18 + I] := FSettings[I];
  for var I := 0 to InterruptCount - 1 do
    Result[40 + I] := FPriorities[I] or (Int64(FTargets[I]) shl 8);
end;

procedure TDevices.RestoreState(const S: TArray<Int64>);
begin
  FDistributorOn := S[0] <> 0;
  FInterfaceOn := S[1] <> 0;
  FMask := Integer(S[2]);
  FEnabled := S[3];
  FLatched := S[4];
  FActive := S[5];
  FIer := Integer(S[6]);
  FLcr := Integer(S[7]);
  FMcr := Integer(S[8]);
  FFcr := Integer(S[9]);
  FScr := Integer(S[10]);
  FDivisor := Integer(S[11]);
  FThrePending := S[12] <> 0;
  // The counter goes on from where it was
  FTimeBase := 0;
  FTimeBase := S[13] - Time;
  Virtual_.Control := Integer(S[14]);
  Virtual_.Compare := S[15];
  Physical.Control := Integer(S[16]);
  Physical.Compare := S[17];
  for var I := 0 to High(FSettings) do
    FSettings[I] := Integer(S[18 + I]);
  for var I := 0 to InterruptCount - 1 do
  begin
    FPriorities[I] := Byte(S[40 + I]);
    FTargets[I] := Byte(S[40 + I] shr 8);
  end;
end;

initialization
  ClockTicks := TStopwatch.Frequency div 1000000;
end.
