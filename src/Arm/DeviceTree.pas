unit Arm.DeviceTree;

// Writes flattened device trees (Devicetree Specification, chapter 5) and the tree that describes
// the devices of TMachine to the kernel.

interface

uses
  System.Generics.Collections,
  System.SysUtils;

type
  TDeviceTreeWriter = class(TRefObject)
  private
    FBlocks: TArray<Byte>;
    FBlockSize: Integer;
    FStrings: TArray<Byte>;
    procedure AddByte(Value: Byte);
    procedure AddWord(Value: Int64);
    procedure AddText(const Text: string);
    procedure Align;
    function StringOffset(const Name: string): Integer;
  public
    procedure BeginNode(const Name: string);
    procedure EndNode;
    procedure Bytes(const Name: string; const Value: TBytes);
    procedure Empty(const Name: string);
    procedure Text(const Name, Value: string);
    // A list of strings
    procedure Texts(const Name: string; const Values: array of string);
    procedure Cells(const Name: string; const Values: array of Int64);
    // The whole blob
    function Finish: TBytes;
  end;

// Seed: random bytes for the kernel, which has no other source of them at the start
function BuildDeviceTree(RamSize: Integer; const Arguments: string; const Seed: TBytes): TBytes;

implementation

uses
  Arm.Devices,
  Arm.SystemMemory;

const
  TokenBeginNode = 1;
  TokenEndNode = 2;
  TokenProp = 3;
  TokenEnd = 9;

procedure TDeviceTreeWriter.AddByte(Value: Byte);
begin
  if FBlockSize = Length(FBlocks) then
    SetLength(FBlocks, FBlockSize * 2 + 1024);
  FBlocks[FBlockSize] := Value;
  Inc(FBlockSize);
end;

procedure TDeviceTreeWriter.AddWord(Value: Int64);
begin
  AddByte((Value shr 24) and 255);
  AddByte((Value shr 16) and 255);
  AddByte((Value shr 8) and 255);
  AddByte(Value and 255);
end;

procedure TDeviceTreeWriter.AddText(const Text: string);
begin
  for var B in TEncoding.UTF8.GetBytes(Text) do
    AddByte(B);
  AddByte(0);
end;

procedure TDeviceTreeWriter.Align;
begin
  while FBlockSize and 3 <> 0 do
    AddByte(0);
end;

function TDeviceTreeWriter.StringOffset(const Name: string): Integer;
begin
  Result := Length(FStrings);
  FStrings := FStrings + TEncoding.UTF8.GetBytes(Name) + [0];
end;

procedure TDeviceTreeWriter.BeginNode(const Name: string);
begin
  AddWord(TokenBeginNode);
  AddText(Name);
  Align;
end;

procedure TDeviceTreeWriter.EndNode;
begin
  AddWord(TokenEndNode);
end;

procedure TDeviceTreeWriter.Bytes(const Name: string; const Value: TBytes);
begin
  AddWord(TokenProp);
  AddWord(Length(Value));
  AddWord(StringOffset(Name));
  for var B in Value do
    AddByte(B);
  Align;
end;

procedure TDeviceTreeWriter.Empty(const Name: string);
begin
  Bytes(Name, nil);
end;

procedure TDeviceTreeWriter.Text(const Name, Value: string);
begin
  Texts(Name, [Value]);
end;

procedure TDeviceTreeWriter.Texts(const Name: string; const Values: array of string);
begin
  var Joined: TBytes := nil;
  for var Value in Values do
    Joined := Joined + TEncoding.UTF8.GetBytes(Value) + [0];
  Bytes(Name, Joined);
end;

procedure TDeviceTreeWriter.Cells(const Name: string; const Values: array of Int64);
begin
  AddWord(TokenProp);
  AddWord(Length(Values) * 4);
  AddWord(StringOffset(Name));
  for var Value in Values do
    AddWord(Value);
end;

function TDeviceTreeWriter.Finish: TBytes;
begin
  AddWord(TokenEnd);
  var Blocks := Copy(FBlocks, 0, FBlockSize);
  FBlockSize := 0;
  // The header, then the empty list of reserved memory (one entry of zeros)
  const HeaderSize = 40;
  const ReservedSize = 16;
  var StringsAt := HeaderSize + ReservedSize + Length(Blocks);
  AddWord($D00DFEED);
  AddWord(StringsAt + Length(FStrings));
  AddWord(HeaderSize + ReservedSize);
  AddWord(StringsAt);
  AddWord(HeaderSize);
  AddWord(17); // the version
  AddWord(16); // the last compatible version
  AddWord(0); // the boot hart
  AddWord(Length(FStrings));
  AddWord(Length(Blocks));
  for var I := 1 to ReservedSize do
    AddByte(0);
  Result := Copy(FBlocks, 0, FBlockSize) + Blocks + FStrings;
end;

function BuildDeviceTree(RamSize: Integer; const Arguments: string; const Seed: TBytes): TBytes;
const
  GicHandle = 1;
  // The kinds and the triggers of interrupts, as the binding of the GIC has them
  Shared = 0;
  Private_ = 1;
  HighLevel = 4;
  ThisCpu = $100;
begin
  var T := TDeviceTreeWriter.Create;
  T.BeginNode('');
  T.Cells('#address-cells', [1]);
  T.Cells('#size-cells', [1]);
  T.Cells('interrupt-parent', [GicHandle]);
  T.Text('compatible', 'puy-arm');
  T.Text('model', 'puy-arm');

  T.BeginNode('chosen');
  T.Text('stdout-path', '/serial@9000000');
  if Arguments <> '' then
    T.Text('bootargs', Arguments);
  T.Bytes('rng-seed', Seed);
  T.EndNode;

  T.BeginNode('memory@40000000');
  T.Text('device_type', 'memory');
  T.Cells('reg', [RamBase, RamSize]);
  T.EndNode;

  T.BeginNode('cpus');
  T.Cells('#address-cells', [1]);
  T.Cells('#size-cells', [0]);
  T.BeginNode('cpu@0');
  T.Text('device_type', 'cpu');
  T.Text('compatible', 'arm,armv8');
  T.Cells('reg', [0]);
  T.EndNode;
  T.EndNode;

  T.BeginNode('psci');
  T.Texts('compatible', ['arm,psci-1.0', 'arm,psci-0.2']);
  T.Text('method', 'hvc');
  T.EndNode;

  T.BeginNode('interrupt-controller@8000000');
  T.Text('compatible', 'arm,cortex-a15-gic');
  T.Cells('reg', [DistributorBase, $1000, InterfaceBase, $2000]);
  T.Cells('#interrupt-cells', [3]);
  T.Cells('#address-cells', [0]);
  T.Empty('interrupt-controller');
  T.Cells('phandle', [GicHandle]);
  T.EndNode;

  T.BeginNode('timer');
  T.Text('compatible', 'arm,armv8-timer');
  T.Empty('always-on');
  // The timers of the secure and the normal EL1, the virtual one, and that of EL2
  T.Cells(
    'interrupts',
    [
      Private_,
      13,
      ThisCpu or HighLevel,
      Private_,
      PhysicalTimerInterrupt - 16,
      ThisCpu or HighLevel,
      Private_,
      VirtualTimerInterrupt - 16,
      ThisCpu or HighLevel,
      Private_,
      10,
      ThisCpu or HighLevel
    ]
  );
  T.EndNode;

  T.BeginNode('serial@9000000');
  T.Text('compatible', 'ns16550a');
  T.Cells('reg', [UartBase, $100]);
  T.Cells('clock-frequency', [1843200]);
  T.Cells('interrupts', [Shared, UartInterrupt - 32, HighLevel]);
  T.EndNode;

  T.BeginNode('rtc@9010000');
  T.Text('compatible', 'google,goldfish-rtc');
  T.Cells('reg', [RtcBase, $1000]);
  T.Cells('interrupts', [Shared, 2, HighLevel]);
  T.EndNode;

  T.EndNode;
  Result := T.Finish;
end;

end.
