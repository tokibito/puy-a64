unit Arm.Boot;

// Puts a kernel in the RAM and makes the CPU ready to enter it, as Documentation/arch/arm64/booting
// of the Linux kernel asks: X0 holds the address of the device tree.

interface

uses
  Arm.Machine,
  System.SysUtils;

// Image: the `Image` of an arm64 kernel, as it is or compressed with Zstandard
procedure BootKernel(Machine: TMachine; const Image: TBytes; const Arguments: string);

implementation

uses
  Arm.DeviceTree,
  Arm.SystemMemory,
  Puy.Bytes,
  Puy.Crypto,
  Puy.Zstd;

const
  // At the offset 56 of the image
  ImageMagic = $644D5241; // 'ARM\x64'

// The bytes, unpacked if they are compressed with Zstandard
function Unpacked(const Bytes: TBytes): TBytes;
begin
  if (Length(Bytes) > 4) and (Bytes[0] = $28) and (Bytes[1] = $B5) and (Bytes[2] = $2F) and
      (Bytes[3] = $FD) then
    ZstdDecompress(Bytes, Result)
  else
    Result := Bytes;
end;

function WholeWords(const Bytes: TBytes): TBytes;
begin
  Result := Bytes;
  SetLength(Result, (Length(Result) + 7) and -8);
end;

procedure BootKernel(Machine: TMachine; const Image: TBytes; const Arguments: string);
begin
  var Kernel := WholeWords(Unpacked(Image));
  if (Length(Kernel) < 64) or (ReadInteger(Kernel, 56) <> ImageMagic) then
    raise EArgumentException.Create('not the image of an arm64 kernel');
  // text_offset and image_size, which counts what the kernel clears too
  var Offset := BytesToInt64s(Kernel, 8, 1)[0];
  var Size := BytesToInt64s(Kernel, 16, 1)[0];
  var Seed: TBytes := nil;
  SetLength(Seed, 64);
  // With the clock that follows the instructions every run is the same
  if not Machine.Devices.HasInstructionClock then
    Seed := TCryptoRandom.Bytes(64);
  var Tree := WholeWords(BuildDeviceTree(Machine.RamSize, Arguments, Seed));
  // In the last 2 MiB of the RAM, out of the way of the kernel
  var TreeAt := RamBase + Machine.RamSize - $200000;
  if RamBase + Offset + Size > TreeAt then
    raise EArgumentException.Create('the kernel does not fit in the RAM');
  Machine.Memory.WriteRam(RamBase + Offset, Kernel, 0, Length(Kernel));
  Machine.Memory.WriteRam(TreeAt, Tree, 0, Length(Tree));
  Machine.X[0] := TreeAt;
  Machine.PC := RamBase + Offset;
end;

end.
