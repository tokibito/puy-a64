unit Arm.Memory;

// The address space of the guest: 4 GiB of 4 KiB pages. A page takes memory only once it is
// touched. A mapping is a mark for each page; a page of the program file is copied on first use.

{$R-}
{$Q-}

interface

uses
  Puy.Bytes,
  System.Generics.Collections,
  System.Math,
  System.SysUtils;

const
  PageSize = 4096;
  PageCount = $100000;
  // The marks of a page (the protection bits are those of mmap)
  ProtRead = 1;
  ProtWrite = 2;
  ProtExec = 4;
  PageMapped = 8;
  // The first touch copies the program file (cleared when something else is mapped there)
  PageImage = 16;

type
  EGuestFault = class(Exception);

  // A part of a file that appears in memory, zero beyond FileSize
  TSegment = record
    Address: Int64;
    Offset: Int64;
    FileSize: Int64;
  end;

  // What the instructions of a CPU see: the pages of one program (TGuestMemory) or the virtual
  // addresses of a whole computer (Arm.SystemMemory)
  TMemory = class(TRefObject)
  public
    // Loads give the bits without a sign
    function Load8(Address: Int64): Int64; virtual; abstract;
    function Load16(Address: Int64): Int64; virtual; abstract;
    function Load32(Address: Int64): Int64; virtual; abstract;
    function Load64(Address: Int64): Int64; virtual; abstract;
    procedure Store8(Address, Value: Int64); virtual; abstract;
    procedure Store16(Address, Value: Int64); virtual; abstract;
    procedure Store32(Address, Value: Int64); virtual; abstract;
    procedure Store64(Address, Value: Int64); virtual; abstract;
    // An atomic access whose address is not a multiple of its size
    procedure Misaligned(Address: Int64; IsWrite: Boolean); virtual; abstract;
    // LDTR and STTR: the accesses until UserRights(False) have the rights of EL0
    procedure UserRights(IsOn: Boolean); virtual;
  end;

  TGuestMemory = class(TMemory)
  private
    // The little-endian 64-bit words of each page; nil until it is touched
    FPages: TArray<TArray<Int64>>;
    FMarks: TBytes;
    // The decoded instructions of a page, for Arm.Cpu; nil until it runs. A change of the mapping
    // drops them; a write does not (a guest that changes its code needs IC IVAU, which stops)
    FCode: TArray<TArray<Int64>>;
    FImage: TBytes;
    FSegments: TArray<TSegment>;
    FTouched: Integer;
    procedure Touch(Address: Int64);
    function WholeWords(Address: Int64; Count: Integer): Integer;
  public
    constructor Create;
    // Sets the pages that hold these addresses; Prot is PROT_*
    procedure Map(Address, Size: Int64; Prot: Integer);
    procedure Unmap(Address, Size: Int64);
    procedure Protect(Address, Size: Int64; Prot: Integer);
    // Moves pages with what they hold to free addresses
    procedure Move(Source, Target, Size: Int64);
    // Whether all of these pages are mapped / free
    function IsMapped(Address, Size: Int64): Boolean;
    function IsFree(Address, Size: Int64): Boolean;
    procedure SetImage(const Image: TBytes; const Segments: TArray<TSegment>);

    function Load8(Address: Int64): Int64; override;
    function Load16(Address: Int64): Int64; override;
    function Load32(Address: Int64): Int64; override;
    function Load64(Address: Int64): Int64; override;
    procedure Store8(Address, Value: Int64); override;
    procedure Store16(Address, Value: Int64); override;
    procedure Store32(Address, Value: Int64); override;
    procedure Store64(Address, Value: Int64); override;
    procedure Misaligned(Address: Int64; IsWrite: Boolean); override;

    function LoadBytes(Address: Int64; Count: Integer): TBytes;
    procedure StoreBytes(Address: Int64; const Bytes: TBytes; Count: Integer);
    // The bytes up to a zero
    function LoadText(Address: Int64): string;

    // The words of the pages: a page that has no memory yet is nil
    property Pages: TArray<TArray<Int64>> read FPages;
    property Code: TArray<TArray<Int64>> read FCode;
    // The pages that take memory
    property TouchedPages: Integer read FTouched;
  end;

implementation

function LastPage(Address, Size: Int64): Int64;
begin
  Result := (Address + Size - 1) shr 12;
  if (Address < 0) or (Size <= 0) or (Result >= PageCount) then
    raise EGuestFault.Create(Format('mapping out of range: 0x%x + 0x%x', [Address, Size]));
end;

procedure TMemory.UserRights(IsOn: Boolean);
begin
  // A program has no other rights
end;

constructor TGuestMemory.Create;
begin
  inherited Create;
  SetLength(FPages, PageCount);
  SetLength(FMarks, PageCount);
  SetLength(FCode, PageCount);
end;

procedure TGuestMemory.SetImage(const Image: TBytes; const Segments: TArray<TSegment>);
begin
  FImage := Image;
  FSegments := Segments;
  for var S in Segments do
    for var I := S.Address shr 12 to LastPage(S.Address, S.FileSize) do
      FMarks[I] := FMarks[I] or PageImage;
end;

procedure TGuestMemory.Map(Address, Size: Int64; Prot: Integer);
begin
  for var I := Address shr 12 to LastPage(Address, Size) do
  begin
    FMarks[I] := Byte(PageMapped or (Prot and 7));
    FCode[I] := nil;
  end;
end;

procedure TGuestMemory.Unmap(Address, Size: Int64);
begin
  for var I := Address shr 12 to LastPage(Address, Size) do
  begin
    FMarks[I] := 0;
    FCode[I] := nil;
    if FPages[I] <> nil then
    begin
      FPages[I] := nil;
      Dec(FTouched);
    end;
  end;
end;

procedure TGuestMemory.Protect(Address, Size: Int64; Prot: Integer);
begin
  for var I := Address shr 12 to LastPage(Address, Size) do
  begin
    FMarks[I] := Byte((FMarks[I] and not 7) or (Prot and 7));
    FCode[I] := nil;
  end;
end;

procedure TGuestMemory.Move(Source, Target, Size: Int64);
begin
  LastPage(Target, Size);
  for var I := 0 to LastPage(Source, Size) - (Source shr 12) do
  begin
    var From := (Source shr 12) + I;
    var To_ := (Target shr 12) + I;
    if (FMarks[From] and PageImage) <> 0 then
      raise EGuestFault.Create('a page of the program file cannot move');
    FMarks[To_] := FMarks[From];
    FPages[To_] := FPages[From];
    FMarks[From] := 0;
    FCode[From] := nil;
    FPages[From] := nil;
  end;
end;

function TGuestMemory.IsMapped(Address, Size: Int64): Boolean;
begin
  for var I := Address shr 12 to LastPage(Address, Size) do
    if FMarks[I] = 0 then
      Exit(False);
  Result := True;
end;

function TGuestMemory.IsFree(Address, Size: Int64): Boolean;
begin
  for var I := Address shr 12 to LastPage(Address, Size) do
    if FMarks[I] <> 0 then
      Exit(False);
  Result := True;
end;

// Gives the page of an address its memory
procedure TGuestMemory.Touch(Address: Int64);
begin
  var Index := Address shr 12;
  if Index >= PageCount then
    raise EGuestFault.Create(Format('no memory at 0x%x', [Address]));
  if FPages[Index] <> nil then
    Exit;
  if (FMarks[Index] and 7) = 0 then
    raise EGuestFault.Create(Format('no memory at 0x%x', [Address]));
  var Words: TArray<Int64> := nil;
  if (FMarks[Index] and PageImage) <> 0 then
  begin
    var Base := Index shl 12;
    var Bytes: TBytes := nil;
    SetLength(Bytes, PageSize);
    for var S in FSegments do
    begin
      var First := Max(S.Address, Base);
      var Limit := Min(S.Address + S.FileSize, Base + PageSize);
      if First < Limit then
        TArray.Copy<Byte>(
          FImage,
          Bytes,
          Integer(First - S.Address + S.Offset),
          Integer(First - Base),
          Integer(Limit - First)
        );
    end;
    Words := BytesToInt64s(Bytes);
  end
  else
    SetLength(Words, PageSize div 8);
  FPages[Index] := Words;
  Inc(FTouched);
end;

function TGuestMemory.Load8(Address: Int64): Int64;
begin
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  Result := (FPages[Page][(Address and 4095) shr 3] shr ((Address and 7) shl 3)) and 255;
end;

function TGuestMemory.Load16(Address: Int64): Int64;
begin
  if (Address and 7) = 7 then
    Exit(Load8(Address) or (Load8(Address + 1) shl 8));
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  Result := (FPages[Page][(Address and 4095) shr 3] shr ((Address and 7) shl 3)) and $FFFF;
end;

function TGuestMemory.Load32(Address: Int64): Int64;
begin
  if (Address and 7) > 4 then
    Exit(Load16(Address) or (Load16(Address + 2) shl 16));
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  Result := (FPages[Page][(Address and 4095) shr 3] shr ((Address and 7) shl 3)) and $FFFFFFFF;
end;

function TGuestMemory.Load64(Address: Int64): Int64;
begin
  var Shift := (Address and 7) shl 3;
  if Shift <> 0 then
  begin
    var Low := Address and -8;
    Exit((Load64(Low) shr Shift) or (Load64(Low + 8) shl (64 - Shift)));
  end;
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  Result := FPages[Page][(Address and 4095) shr 3];
end;

procedure TGuestMemory.Store8(Address, Value: Int64);
begin
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  var At := (Address and 4095) shr 3;
  var Shift := (Address and 7) shl 3;
  FPages[Page][At] := (FPages[Page][At] and not (Int64(255) shl Shift)) or
      ((Value and 255) shl Shift);
end;

procedure TGuestMemory.Store16(Address, Value: Int64);
begin
  if (Address and 7) = 7 then
  begin
    Store8(Address, Value);
    Store8(Address + 1, Value shr 8);
    Exit;
  end;
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  var At := (Address and 4095) shr 3;
  var Shift := (Address and 7) shl 3;
  FPages[Page][At] := (FPages[Page][At] and not (Int64($FFFF) shl Shift)) or
      ((Value and $FFFF) shl Shift);
end;

procedure TGuestMemory.Store32(Address, Value: Int64);
begin
  if (Address and 7) > 4 then
  begin
    Store16(Address, Value);
    Store16(Address + 2, Value shr 16);
    Exit;
  end;
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  var At := (Address and 4095) shr 3;
  var Shift := (Address and 7) shl 3;
  FPages[Page][At] := (FPages[Page][At] and not (Int64($FFFFFFFF) shl Shift)) or
      ((Value and $FFFFFFFF) shl Shift);
end;

procedure TGuestMemory.Store64(Address, Value: Int64);
begin
  if (Address and 7) <> 0 then
  begin
    Store32(Address, Value);
    Store32(Address + 4, Value shr 32);
    Exit;
  end;
  var Page := Address shr 12;
  if (Page >= PageCount) or (FPages[Page] = nil) then
    Touch(Address);
  FPages[Page][(Address and 4095) shr 3] := Value;
end;

procedure TGuestMemory.Misaligned(Address: Int64; IsWrite: Boolean);
begin
  raise EGuestFault.Create(Format('misaligned atomic access at 0x%x', [Address]));
end;

// How many of Count bytes at an address are whole words of its page, which then has memory
function TGuestMemory.WholeWords(Address: Int64; Count: Integer): Integer;
begin
  if ((Address and 7) <> 0) or (Count < 8) then
    Exit(0);
  Touch(Address);
  Result := Min(Count, PageSize - Integer(Address and 4095)) shr 3;
end;

function TGuestMemory.LoadBytes(Address: Int64; Count: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, Count);
  var I := 0;
  while I < Count do
  begin
    var A := Address + I;
    var Words := WholeWords(A, Count - I);
    if Words = 0 then
    begin
      Result[I] := Byte(Load8(A));
      Inc(I);
    end
    else
    begin
      ArrayToBytes(FPages[A shr 12], Integer(A and 4095) shr 3, Words, Result, I);
      Inc(I, Words * 8);
    end;
  end;
end;

procedure TGuestMemory.StoreBytes(Address: Int64; const Bytes: TBytes; Count: Integer);
begin
  var I := 0;
  while I < Count do
  begin
    var A := Address + I;
    var Words := WholeWords(A, Count - I);
    if Words = 0 then
    begin
      Store8(A, Bytes[I]);
      Inc(I);
    end
    else
    begin
      BytesToArray(Bytes, I, FPages[A shr 12], Integer(A and 4095) shr 3, Words);
      Inc(I, Words * 8);
    end;
  end;
end;

function TGuestMemory.LoadText(Address: Int64): string;
begin
  var Count := 0;
  while Load8(Address + Count) <> 0 do
    Inc(Count);
  Result := TEncoding.UTF8.GetString(LoadBytes(Address, Count));
end;

end.
