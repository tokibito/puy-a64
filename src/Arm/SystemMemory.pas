unit Arm.SystemMemory;

// The memory of a whole computer as its CPU sees it: the RAM, the devices, and the translation of
// virtual addresses (stage 1 of VMSAv8-64 with pages of 4 KiB, in software).
//
// The RAM is one array of 64-bit words. The TLB has as many slots as the RAM has pages, one per
// page number modulo that count, and a slot holds what to add to a virtual address to get the
// offset in the RAM. An address that shares the slot of another page is a multiple of the size of
// the RAM away from it, so the sum is outside the RAM. The instruction loop needs no comparison
// for that: it takes the exception for the wrong index and comes here (DECISIONS.md D-14).

{$R-}
{$Q-}

interface

uses
  Arm.Memory,
  System.SysUtils;

const
  RamBase = $40000000;

  // The level and the kind of an access, as indexes
  AccessRead = 0;
  AccessWrite = 1;
  AccessFetch = 2;

  // The slots for the pages of instructions
  FetchSlots = 1024;

type
  // The guest gets an exception for a memory access: the fields of ESR_EL1 and FAR_EL1 are in
  // TSystemMemory.FaultStatus and the other properties
  EGuestAbort = class(Exception);

  // What is at the physical addresses outside the RAM
  TBus = class(TRefObject)
  public
    // False: nothing is there
    function Read(Address: Int64; Size: Integer; out Value: Int64): Boolean; virtual; abstract;
    function Write(Address: Int64; Size: Integer; Value: Int64): Boolean; virtual; abstract;
  end;

  // The words to add: one for each slot
  TDeltas = TArray<Int64>;

  TSystemMemory = class(TMemory)
  private
    FBus: TBus;
    FRam: TArray<Int64>;
    FRamSize: Int64;
    FSlots: Int64;
    // The tables of EL0 and EL1, and those of the current level
    FReadTables: TArray<TDeltas>;
    FWriteTables: TArray<TDeltas>;
    FReads: TDeltas;
    FWrites: TDeltas;
    FLevel: Integer;
    FOwnLevel: Integer;
    // The slots with global pages and those with pages of one address space, and for each slot
    // SlotGlobal and SlotLocal: whether it is on the lists
    FGlobal: TArray<Integer>;
    FGlobalCount: Integer;
    FLocal: TArray<Integer>;
    FLocalCount: Integer;
    FMarks: TBytes;
    // Which 2 MiB blocks (modulo their count here) have pages in the TLB
    FBlocks: TArray<Boolean>;
    FAnyBlock: Boolean;

    // The decoded instructions of the pages of the RAM
    FCode: TArray<TArray<Int64>>;
    // The pages that instructions were run from: the address, plus 4 for EL0
    FFetchTags: TArray<Int64>;
    FFetchCode: TArray<TArray<Int64>>;
    FNoTags: TArray<Int64>;

    // The registers of the translation
    FEnabled: Boolean;
    FTables0: Int64;
    FTables1: Int64;
    FControl: Int64;
    FAsid: Int64;

    FBusUsed: Boolean;
    FFaultStatus: Integer;
    FFaultAddress: Int64;
    FFaultIsWrite: Boolean;
    // What the last translation found
    FFoundReadOnly: Boolean;
    FFoundLocal: Boolean;
    FFoundBlock: Boolean;

    procedure Fail(Address: Int64; Status, Access: Integer);
    function ReadTable(Address, Entry: Int64; Level, Access: Integer): Int64;
    procedure Fill(Address, Physical: Int64; Access: Integer);
    procedure ClearSlot(Slot: Integer);
    // The index in FRam of the word that holds an address, or -1: it is Physical, on the bus
    function Place(Address: Int64; Access: Integer; out Physical: Int64): Int64;
    function LoadPart(Address: Int64; Size: Integer): Int64;
    procedure StorePart(Address, Value: Int64; Size: Integer);
  public
    // RamSize: a power of 2, at least 16 MiB
    constructor Create(ARamSize: Int64; ABus: TBus);

    function Load8(Address: Int64): Int64; override;
    function Load16(Address: Int64): Int64; override;
    function Load32(Address: Int64): Int64; override;
    function Load64(Address: Int64): Int64; override;
    procedure Store8(Address, Value: Int64); override;
    procedure Store16(Address, Value: Int64); override;
    procedure Store32(Address, Value: Int64); override;
    procedure Store64(Address, Value: Int64); override;
    procedure Misaligned(Address: Int64; IsWrite: Boolean); override;
    procedure UserRights(IsOn: Boolean); override;

    // The physical address, for an access of the current level. Raises EGuestAbort
    function Translate(Address: Int64; Access: Integer): Int64;
    // How many bytes from an address on are in the RAM and in the same page; their offset in it
    function Chunk(Address: Int64; Access: Integer; out Offset: Int64): Integer;
    // The decoded instructions of the page of an address: 1024, and what is behind them
    function CodeOf(Address: Int64; PageEnd: Int64): TArray<Int64>;
    function InstructionAt(Address: Int64): Int64;

    // Whether a device was read or written since the last call
    function TakeBusUsed: Boolean;

    // The registers of the CPU that the translation follows
    procedure SetControl(IsEnabled: Boolean; Control: Int64);
    procedure SetTables(Tables0, Tables1: Int64);
    // EL0 or EL1
    procedure SetLevel(Level: Integer);

    procedure FlushAll;
    // What is not global: another address space comes
    procedure FlushLocal;
    procedure FlushAddress(Address: Int64);
    // The instructions of the page of an address changed
    procedure DropCode(Address: Int64);
    procedure DropAllCode;

    // Physical addresses, for what comes from outside
    procedure WriteRam(Address: Int64; const Bytes: TBytes; Offset, Count: Integer);
    function ReadRam(Address: Int64; Count: Integer): TBytes;

    property Ram: TArray<Int64> read FRam;
    property RamSize: Int64 read FRamSize;
    // The mask for the number of a page that gives its slot
    property Slots: Int64 read FSlots;
    property Reads: TDeltas read FReads;
    property Writes: TDeltas read FWrites;
    property Level: Integer read FLevel;
    property FetchTags: TArray<Int64> read FFetchTags;
    property FetchCode: TArray<TArray<Int64>> read FFetchCode;

    // The fault status code
    property FaultStatus: Integer read FFaultStatus;
    property FaultAddress: Int64 read FFaultAddress;
    property FaultIsWrite: Boolean read FFaultIsWrite;
  end;

implementation

uses
  Puy.Bytes,
  System.Generics.Collections;

const
  PageMask = Int64(-4096);
  // In a slot without a page. An address that this would lead into the RAM has bits in its middle
  // that no canonical address has
  NoDelta = (Int64(1) shl 62) + (Int64(1) shl 50);
  SlotGlobal = 1;
  SlotLocal = 2;

  BlockCount = 4096;

  // Fault status codes; the first three are plus the level of the table
  FaultTranslation = 4;
  FaultAccessFlag = 8;
  FaultPermission = 12;
  FaultExternal = $10;
  FaultExternalTable = $14;
  FaultAlignment = $21;

function NewDeltas(Count: Int64): TDeltas;
begin
  Result := nil;
  SetLength(Result, Count);
  for var I := 0 to High(Result) do
    Result[I] := NoDelta;
end;

constructor TSystemMemory.Create(ARamSize: Int64; ABus: TBus);
begin
  inherited Create;
  if (ARamSize < 1 shl 24) or (ARamSize > 1 shl 30) or (ARamSize and (ARamSize - 1) <> 0) then
    raise EArgumentException.Create(
      'the size of the RAM must be a power of 2 from 16 MiB to 1 GiB'
    );
  FBus := ABus;
  FRamSize := ARamSize;
  SetLength(FRam, ARamSize shr 3);
  var Pages := ARamSize shr 12;
  FSlots := Pages - 1;
  FReadTables := [NewDeltas(Pages), NewDeltas(Pages)];
  FWriteTables := [NewDeltas(Pages), NewDeltas(Pages)];
  SetLength(FMarks, Pages);
  SetLength(FGlobal, Pages);
  SetLength(FLocal, Pages);
  SetLength(FCode, Pages);
  SetLength(FBlocks, BlockCount);
  SetLength(FNoTags, FetchSlots);
  for var I := 0 to FetchSlots - 1 do
    FNoTags[I] := -1;
  FFetchTags := Copy(FNoTags);
  SetLength(FFetchCode, FetchSlots);
  SetLevel(1);
end;

procedure TSystemMemory.SetLevel(Level: Integer);
begin
  FLevel := Level;
  FReads := FReadTables[Level];
  FWrites := FWriteTables[Level];
end;

procedure TSystemMemory.UserRights(IsOn: Boolean);
begin
  if IsOn then
  begin
    FOwnLevel := FLevel;
    SetLevel(0);
  end
  else
    SetLevel(FOwnLevel);
end;

{ The translation }

procedure TSystemMemory.Fail(Address: Int64; Status, Access: Integer);
begin
  FFaultStatus := Status;
  FFaultAddress := Address;
  FFaultIsWrite := Access = AccessWrite;
  raise EGuestAbort.Create('a memory access failed');
end;

procedure TSystemMemory.Misaligned(Address: Int64; IsWrite: Boolean);
begin
  if IsWrite then
    Fail(Address, FaultAlignment, AccessWrite)
  else
    Fail(Address, FaultAlignment, AccessRead);
end;

// An entry of a translation table
function TSystemMemory.ReadTable(Address, Entry: Int64; Level, Access: Integer): Int64;
begin
  var Offset := Entry - RamBase;
  if (Offset < 0) or (Offset >= FRamSize) then
    Fail(Address, FaultExternalTable + Level, Access);
  Result := FRam[Offset shr 3];
end;

function TSystemMemory.Translate(Address: Int64; Access: Integer): Int64;
begin
  Result := 0;
  FFoundReadOnly := False;
  FFoundLocal := False;
  FFoundBlock := False;
  if not FEnabled then
    Exit(Address);

  // Which half, and whether the top byte is a tag
  var IsHigh := (Address shr 55) and 1 <> 0;
  var SizeShift := 0;
  var Tables := FTables0;
  var IgnoresTop := (FControl shr 37) and 1 <> 0;
  var IsOff := (FControl shr 7) and 1 <> 0;
  if IsHigh then
  begin
    SizeShift := 16;
    Tables := FTables1;
    IgnoresTop := (FControl shr 38) and 1 <> 0;
    IsOff := (FControl shr 23) and 1 <> 0;
  end;
  var Bits := 64 - Integer((FControl shr SizeShift) and 63);
  // The first level: each one resolves 9 bits
  var Level := 4 - (Bits - 12 + 8) div 9;
  var Top := Address;
  if IgnoresTop then
    Top := (Address shl 8).ShiftRightArithmetic(8);
  Top := Top.ShiftRightArithmetic(Bits);
  if IsOff or (IsHigh and (Top <> -1)) or (not IsHigh and (Top <> 0)) then
    Fail(Address, FaultTranslation, Access);

  var Table := Tables and $FFFFFFFFF000;
  // What the entries of the tables forbid for all that is below them
  var NoUserFetch := False;
  var NoKernelFetch := False;
  var NoUser := False;
  var NoWrite := False;
  var Inside := Address and ((Int64(1) shl Bits) - 1);
  while True do
  begin
    var Shift := 39 - 9 * Level;
    var Index := (Inside shr Shift) and 511;
    var Entry := ReadTable(Address, Table + (Index shl 3), Level, Access);
    if (Entry and 1 = 0) or ((Entry and 2 = 0) and ((Level = 3) or (Level = 0))) then
      Fail(Address, FaultTranslation + Level, Access);
    if (Level < 3) and (Entry and 2 <> 0) then
    begin
      NoKernelFetch := NoKernelFetch or ((Entry shr 59) and 1 <> 0);
      NoUserFetch := NoUserFetch or ((Entry shr 60) and 1 <> 0);
      NoUser := NoUser or ((Entry shr 61) and 1 <> 0);
      NoWrite := NoWrite or ((Entry shr 62) and 1 <> 0);
      Table := Entry and $FFFFFFFFF000;
      Inc(Level);
      Continue;
    end;

    if Entry and $400 = 0 then
      Fail(Address, FaultAccessFlag + Level, Access);
    NoUser := NoUser or (Entry and $40 = 0);
    NoWrite := NoWrite or (Entry and $80 <> 0);
    var IsForbidden := False;
    if Access = AccessFetch then
    begin
      if FLevel = 0 then
        IsForbidden := NoUser or NoUserFetch or ((Entry shr 54) and 1 <> 0)
      else
        // EL1 never runs what EL0 can write
        IsForbidden := NoKernelFetch or ((Entry shr 53) and 1 <> 0) or not (NoUser or NoWrite);
    end
    else
      IsForbidden := ((FLevel = 0) and NoUser) or ((Access = AccessWrite) and NoWrite);
    if IsForbidden then
      Fail(Address, FaultPermission + Level, Access);
    FFoundReadOnly := NoWrite;
    FFoundLocal := Entry and $800 <> 0;
    FFoundBlock := Level < 3;
    var Mask := (Int64(1) shl Shift) - 1;
    Exit((Entry and $FFFFFFFFF000 and not Mask) or (Address and Mask));
  end;
end;

// Keeps the translation of a page of the RAM
procedure TSystemMemory.Fill(Address, Physical: Int64; Access: Integer);
begin
  // With a tag in the top byte the loop could not use it
  var Top := Address.ShiftRightArithmetic(48);
  if (Top <> 0) and (Top <> -1) and FEnabled then
    Exit;
  var Slot := Integer((Address shr 12) and FSlots);
  var Delta := (Physical and PageMask) - RamBase - (Address and PageMask);
  FReads[Slot] := Delta;
  if FFoundReadOnly then
    FWrites[Slot] := NoDelta
  else
    FWrites[Slot] := Delta;
  if FFoundLocal then
  begin
    if FMarks[Slot] and SlotLocal = 0 then
    begin
      FLocal[FLocalCount] := Slot;
      Inc(FLocalCount);
      FMarks[Slot] := FMarks[Slot] or SlotLocal;
    end;
  end
  else if FMarks[Slot] and SlotGlobal = 0 then
  begin
    FGlobal[FGlobalCount] := Slot;
    Inc(FGlobalCount);
    FMarks[Slot] := FMarks[Slot] or SlotGlobal;
  end;
  if FFoundBlock then
  begin
    FBlocks[(Address shr 21) and (BlockCount - 1)] := True;
    FAnyBlock := True;
  end;
end;

function TSystemMemory.Place(Address: Int64; Access: Integer; out Physical: Int64): Int64;
begin
  var Slot := (Address shr 12) and FSlots;
  if Access = AccessWrite then
    Result := (Address + FWrites[Slot]) shr 3
  else
    Result := (Address + FReads[Slot]) shr 3;
  Physical := 0;
  if (Result >= 0) and (Result < Length(FRam)) then
    Exit;
  Physical := Translate(Address, Access);
  var Offset := Physical - RamBase;
  if (Offset < 0) or (Offset >= FRamSize) then
    Exit(-1);
  Fill(Address, Physical, Access);
  Result := Offset shr 3;
end;

{ Loads and stores }

// Size: 1, 2, 4 or 8 bytes
function TSystemMemory.LoadPart(Address: Int64; Size: Integer): Int64;
begin
  if (Address and 4095) + Size > 4096 then
  begin
    // Over the end of the page
    var Half := Size shr 1;
    Exit(LoadPart(Address, Half) or (LoadPart(Address + Half, Half) shl (Half * 8)));
  end;
  var Physical: Int64;
  var At := Place(Address, AccessRead, Physical);
  if At < 0 then
  begin
    FBusUsed := True;
    if not FBus.Read(Physical, Size, Result) then
      Fail(Address, FaultExternal, AccessRead);
    Exit;
  end;
  var Shift := Integer(Address and 7) shl 3;
  Result := FRam[At] shr Shift;
  if Shift + Size * 8 > 64 then
    Result := Result or (FRam[At + 1] shl (64 - Shift));
  if Size < 8 then
    Result := Result and ((Int64(1) shl (Size * 8)) - 1);
end;

procedure TSystemMemory.StorePart(Address, Value: Int64; Size: Integer);
begin
  if (Address and 4095) + Size > 4096 then
  begin
    // Nothing is written unless both pages can be
    var Half := Size shr 1;
    Translate(Address, AccessWrite);
    Translate((Address + Size - 1) and PageMask, AccessWrite);
    StorePart(Address, Value, Half);
    StorePart(Address + Half, Value shr (Half * 8), Half);
    Exit;
  end;
  var Mask: Int64 := -1;
  if Size < 8 then
    Mask := (Int64(1) shl (Size * 8)) - 1;
  Value := Value and Mask;
  var Physical: Int64;
  var At := Place(Address, AccessWrite, Physical);
  if At < 0 then
  begin
    FBusUsed := True;
    if not FBus.Write(Physical, Size, Value) then
      Fail(Address, FaultExternal, AccessWrite);
    Exit;
  end;
  var Shift := Integer(Address and 7) shl 3;
  FRam[At] := (FRam[At] and not (Mask shl Shift)) or (Value shl Shift);
  if Shift + Size * 8 > 64 then
    FRam[At + 1] := (FRam[At + 1] and not (Mask shr (64 - Shift))) or (Value shr (64 - Shift));
end;

function TSystemMemory.Load8(Address: Int64): Int64;
begin
  Result := LoadPart(Address, 1);
end;

function TSystemMemory.Load16(Address: Int64): Int64;
begin
  Result := LoadPart(Address, 2);
end;

function TSystemMemory.Load32(Address: Int64): Int64;
begin
  Result := LoadPart(Address, 4);
end;

function TSystemMemory.Load64(Address: Int64): Int64;
begin
  Result := LoadPart(Address, 8);
end;

procedure TSystemMemory.Store8(Address, Value: Int64);
begin
  StorePart(Address, Value, 1);
end;

procedure TSystemMemory.Store16(Address, Value: Int64);
begin
  StorePart(Address, Value, 2);
end;

procedure TSystemMemory.Store32(Address, Value: Int64);
begin
  StorePart(Address, Value, 4);
end;

procedure TSystemMemory.Store64(Address, Value: Int64);
begin
  StorePart(Address, Value, 8);
end;

function TSystemMemory.Chunk(Address: Int64; Access: Integer; out Offset: Int64): Integer;
begin
  var Elsewhere: Int64;
  var At := Place(Address, Access, Elsewhere);
  if At < 0 then
    Fail(Address, FaultExternal, Access);
  Offset := (At shl 3) + (Address and 7);
  Result := 4096 - Integer(Address and 4095);
end;

function TSystemMemory.TakeBusUsed: Boolean;
begin
  Result := FBusUsed;
  FBusUsed := False;
end;

{ Instructions }

function TSystemMemory.CodeOf(Address: Int64; PageEnd: Int64): TArray<Int64>;
begin
  var Slot := Integer((Address shr 12) and (FetchSlots - 1));
  var Tag := (Address and PageMask) or (4 * (1 - FLevel));
  if FFetchTags[Slot] = Tag then
    Exit(FFetchCode[Slot]);
  var Page := (Translate(Address, AccessFetch) - RamBase) shr 12;
  if (Page < 0) or (Page > FSlots) then
    Fail(Address, FaultExternal, AccessFetch);
  if FCode[Page] = nil then
  begin
    var Fresh: TArray<Int64> := nil;
    SetLength(Fresh, 1025);
    Fresh[1024] := PageEnd;
    FCode[Page] := Fresh;
  end;
  Result := FCode[Page];
  FFetchTags[Slot] := Tag;
  FFetchCode[Slot] := Result;
end;

function TSystemMemory.InstructionAt(Address: Int64): Int64;
begin
  var Offset := Translate(Address, AccessFetch) - RamBase;
  if (Offset < 0) or (Offset >= FRamSize) then
    Fail(Address, FaultExternal, AccessFetch);
  Result := (FRam[Offset shr 3] shr ((Offset and 4) shl 3)) and $FFFFFFFF;
end;

procedure TSystemMemory.DropCode(Address: Int64);
begin
  var Page := (Translate(Address, AccessRead) - RamBase) shr 12;
  if (Page < 0) or (Page > FSlots) or (FCode[Page] = nil) then
    Exit;
  FCode[Page] := nil;
  FFetchTags := Copy(FNoTags);
end;

procedure TSystemMemory.DropAllCode;
begin
  FCode := nil;
  SetLength(FCode, FSlots + 1);
  FFetchTags := Copy(FNoTags);
end;

{ The TLB }

procedure TSystemMemory.SetControl(IsEnabled: Boolean; Control: Int64);
begin
  FEnabled := IsEnabled;
  FControl := Control;
  FlushAll;
end;

procedure TSystemMemory.SetTables(Tables0, Tables1: Int64);
begin
  if Tables1 and $FFFFFFFFFFFF <> FTables1 and $FFFFFFFFFFFF then
    FlushAll
  else
    FlushLocal;
  FTables0 := Tables0;
  FTables1 := Tables1;
end;

procedure TSystemMemory.ClearSlot(Slot: Integer);
begin
  FReadTables[0][Slot] := NoDelta;
  FReadTables[1][Slot] := NoDelta;
  FWriteTables[0][Slot] := NoDelta;
  FWriteTables[1][Slot] := NoDelta;
end;

procedure TSystemMemory.FlushAll;
begin
  FlushLocal;
  for var I := 0 to FGlobalCount - 1 do
  begin
    ClearSlot(FGlobal[I]);
    FMarks[FGlobal[I]] := 0;
  end;
  FGlobalCount := 0;
  if FAnyBlock then
  begin
    FAnyBlock := False;
    FBlocks := nil;
    SetLength(FBlocks, BlockCount);
  end;
end;

procedure TSystemMemory.FlushLocal;
begin
  // The pages of instructions, global or not
  FFetchTags := Copy(FNoTags);
  for var I := 0 to FLocalCount - 1 do
  begin
    var Slot := FLocal[I];
    ClearSlot(Slot);
    FMarks[Slot] := FMarks[Slot] and not SlotLocal;
  end;
  FLocalCount := 0;
end;

procedure TSystemMemory.FlushAddress(Address: Int64);
begin
  var Page := Address shr 12;
  // The slot stays on its list, which costs nothing more than clearing it once again
  ClearSlot(Integer(Page and FSlots));
  var Slot := Integer(Page and (FetchSlots - 1));
  FFetchTags[Slot] := -1;
  if FAnyBlock and FBlocks[(Address shr 21) and (BlockCount - 1)] then
  begin
    // It may be the address of a block, whose pages were kept one by one
    var First := Page and -512;
    for var I := 0 to 511 do
      ClearSlot(Integer((First + I) and FSlots));
    FFetchTags := Copy(FNoTags);
  end;
end;

{ From outside }

procedure TSystemMemory.WriteRam(Address: Int64; const Bytes: TBytes; Offset, Count: Integer);
begin
  var At := Address - RamBase;
  if (At < 0) or (At + Count > FRamSize) then
    raise EArgumentException.Create('the bytes do not fit in the RAM');
  if (At or Count) and 7 <> 0 then
    raise EArgumentException.Create('not whole words');
  BytesToArray(Bytes, Offset, FRam, Integer(At shr 3), Count shr 3);
end;

function TSystemMemory.ReadRam(Address: Int64; Count: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, Count);
  var At := Address - RamBase;
  for var I := 0 to Count - 1 do
    Result[I] := Byte(FRam[(At + I) shr 3] shr (((At + I) and 7) shl 3));
end;

end.
