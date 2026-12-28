unit Arm.Machine;

// A computer with one arm64 CPU (EL1 and EL0), its MMU (Arm.SystemMemory) and a few devices
// (Arm.Devices). The CPU is Arm.Cpu plus what an operating system needs: the exceptions, the
// system registers, and a loop whose loads and stores go through the TLB.
//
// Written from the Arm Architecture Reference Manual, the PSCI specification, and what the Linux
// kernel asks of them.

{$R-}
{$Q-}

interface

uses
  Arm.Cpu,
  Arm.Devices,
  Arm.Memory,
  Arm.SystemMemory,
  System.Generics.Collections,
  System.SysUtils;

type
  TMachineState = (Running, PoweredOff, Rebooting, Failed);

  TMachine = class(TCpu)
  private
    FMemory: TSystemMemory;
    FDevices: TDevices;
    // The system registers, by the number that the instruction has for them (SysReg)
    FSys: TArray<Int64>;
    // Those that only hold what is written to them, and those that cannot be written
    FIsPlain: TArray<Boolean>;
    FIsFixed: TArray<Boolean>;
    // The exception level, and the stack pointer that is not in X: that of the other level
    FLevel: Integer;
    FUsesOwnStack: Boolean; // SPSel
    FOtherStack: Int64;
    // The instructions of this slice up to the current one
    FDone: Int64;
    FInterruptLine: Boolean;
    // The number in the last SVC
    FCallNumber: Integer;
    FWaiting: Boolean;
    FStopped: Boolean;
    FState: TMachineState;
    FFailure: string;
    // The instructions of programs that the CPU does not have: the count and the last of them
    FUnknownCount: Integer;
    FLastUnknown: string;
    FAsksForFeatures: Boolean;
    // For the copies of blocks
    FZeros: TArray<Int64>;
    FPattern: TArray<Int64>;
    FPatternValue: Int64;
    FSource: TBytes;
    FTarget: TBytes;

    procedure Define(const Registers: array of Integer);
    procedure SetFixed(Number: Integer; Value: Int64);
    procedure SetUp;
    procedure RunSlice(Count: Int64);
    procedure Fail(const Text: string);

    // The exceptions
    function Status: Int64;
    procedure SetStatus(Value: Int64);
    // Goes to the vector at Offset; Return is what ELR_EL1 gets
    procedure Enter(Offset: Integer; Return: Int64);
    procedure Synchronous(Code: Integer; Details, Return: Int64);
    procedure TakeAbort(IsFetch: Boolean);

    function ReadRegister(Number: Integer; W: Int64): Int64;
    procedure WriteRegister(Number: Integer; Value, W: Int64);
    procedure Maintain(Number: Integer; Value, W: Int64);
    procedure FlushFor(Number: Integer; Value, W: Int64);
    procedure FollowControl;
    procedure FirmwareCall;

    procedure CopyBytes(Source, Target: Int64; Count: Integer);
    procedure FillBytes(Target: Int64; Count: Integer; Value: Int64);
    procedure ZeroSystemBlock(Address: Int64);
    procedure CopyMemory(W: Int64);
    procedure FillMemory(W: Int64);
    function GetInstructionCount: Int64;
    function GetRamSize: Integer;
  protected
    procedure Undefined(W: Int64); override;
    function Decode(W: Int64): Int64; override;
    function InstructionAt(Address: Int64): Int64; override;
    procedure System(W: Int64); override;
    procedure MemoryCopy(W: Int64); override;
  public
    // RamSize: a power of 2, from 16 MiB to 1 GiB
    constructor Create(ARamSize: Integer);

    // Runs about Count instructions; fewer when the CPU waits for an interrupt (Waiting) or the
    // machine stops (State)
    procedure RunFor(Count: Int64);

    // The state as numbers, without the RAM, for the snapshots
    function SaveState: TArray<Int64>;
    procedure RestoreState(const S: TArray<Int64>);

    property Memory: TSystemMemory read FMemory;
    property Devices: TDevices read FDevices;
    property RamSize: Integer read GetRamSize;
    property InstructionCount: Int64 read GetInstructionCount;
    property State: TMachineState read FState;
    property Failure: string read FFailure;
    property Waiting: Boolean read FWaiting;
    // A system register
    function Peek(Number: Integer): Int64;
    property UnknownCount: Integer read FUnknownCount;
    property LastUnknown: string read FLastUnknown;
  end;

{$IFDEF COUNT_OPS}
var
  // How often each operation ran (tools/genloop.pas --count), and the words that the general code
  // ran. OtherCounts: the starts of the loop, the misses of the TLB, the exceptions
  OpCounts: TArray<Int64>;
  SlowWords: TDictionary<Int64, Int64>;
  OtherCounts: TArray<Int64>;

function OperationNames: string;
{$ENDIF}

implementation

uses
  Puy.Bytes;

const
  // The system registers as instructions name them: op0 = 3 in bit 14, op1 from bit 11 on, CRn
  // from bit 7 on, CRm from bit 3 on, op2
  SysMdscr = $0012;
  SysOsLockStatus = $008C;
  SysMidr = $4000;
  SysMpidr = $4005;
  SysPfr0 = $4020;
  SysDfr0 = $4028;
  SysIsar0 = $4030;
  SysIsar1 = $4031;
  SysIsar2 = $4032;
  SysMmfr0 = $4038;
  SysControl = $4080; // SCTLR_EL1
  SysTables0 = $4100; // TTBR0_EL1
  SysTables1 = $4101; // TTBR1_EL1
  SysTranslation = $4102; // TCR_EL1
  SysSavedStatus = $4200; // SPSR_EL1
  SysReturn = $4201; // ELR_EL1
  SysUserStack = $4208; // SP_EL0
  SysStackSelect = $4210; // SPSel
  SysCurrentLevel = $4212; // CurrentEL
  SysSyndrome = $4290; // ESR_EL1
  SysFaultAddress = $4300; // FAR_EL1
  SysPhysical = $43A0; // PAR_EL1
  SysVectors = $4600; // VBAR_EL1
  SysCacheType = $5801; // CTR_EL0
  SysZeroBlock = $5807; // DCZID_EL0
  SysFlags = $5A10; // NZCV
  SysDaif = $5A11;
  SysFrequency = $5F00; // CNTFRQ_EL0
  SysPhysicalCount = $5F01;
  SysVirtualCount = $5F02;
  SysPhysicalTimer = $5F10; // CNTP_TVAL_EL0, then CTL and CVAL
  SysVirtualTimer = $5F18; // CNTV_TVAL_EL0, then CTL and CVAL
  RegisterCount = $8000;

  DaifInterrupt = $80;

  // The classes of exceptions, in ESR_EL1
  ClassUnknown = $00;
  ClassCall = $15;
  ClassFetchAbort = $20; // plus 1 from EL1
  ClassMisalignedPC = $22;
  ClassDataAbort = $24; // plus 1 from EL1
  ClassBreakpoint = $3C;

  // Where the vectors are
  VectorFromKernelSP0 = $000;
  VectorFromKernel = $200;
  VectorFromUser = $400;
  VectorInterrupt = $80;

  Low32 = $FFFFFFFF;

  // What the flags are, as the loop keeps them (Arm.Cpu)
  KindFlags = 0;
  KindLogic = 1;
  KindWide = 2;
  KindNarrow = 3;

  // Written by tools/genloop.pas from Loop.tmpl and System.weights: do not edit
  // <generated numbers>
  opUNDECODED = 0;
  opADDX = 1;
  opLDRXR = 2;
  opANDSW = 3;
  opCCMPWI = 4;
  opLDRSBWPOST = 5;
  opANDX = 6;
  opCCMPW = 7;
  opSUBSW = 8;
  opBICW = 9;
  opLDRSW = 10;
  opSTRXR = 11;
  opMADDX = 12;
  opPAGEEND = 13;
  opANDSWI = 14;
  opBLR = 15;
  opCBZW = 16;
  opCSELX = 17;
  opCSINCX = 18;
  opADDW = 19;
  opADRX = 20;
  opCMPWI = 21;
  opCBZX = 22;
  opNOP = 23;
  opUBFX = 24;
  opMOVX = 25;
  opLDRBPOST = 26;
  opBCOND = 27;
  opADDSXTW = 28;
  opLSLVW = 29;
  opSETHIGH = 30;
  opLSLVX = 31;
  opBLS = 32;
  opLDRBR = 33;
  opLDRSBWR = 34;
  opSTRQ = 35;
  opBLE = 36;
  opLDRQ = 37;
  opORRWI = 38;
  opMOVK = 39;
  opCMPXI = 40;
  opCBNZW = 41;
  opSTRBR = 42;
  opSXTW = 43;
  opMRSREG = 44;
  opLDRSBXR = 45;
  opSUBXL = 46;
  opSUBSWI = 47;
  opCCMPX = 48;
  opLSLWI = 49;
  opANDSX = 50;
  opSUBSXI = 51;
  opLDRH = 52;
  opSTRH = 53;
  opTBNZ = 54;
  opBLO = 55;
  opORRW = 56;
  opSUBSX = 57;
  opMSRDAIF = 58;
  opADDWL = 59;
  opSLOWB = 60;
  opSETW = 61;
  opSBFXX = 62;
  opSTPW = 63;
  opLDPW = 64;
  opLSRVX = 65;
  opBR = 66;
  opSTRX = 67;
  opADDXL = 68;
  opEORX = 69;
  opDAIFCLR = 70;
  opSTRBPOST = 71;
  opSVC = 72;
  opEORXI = 73;
  opLSRVW = 74;
  opMOVKW = 75;
  opUBFIZ = 76;
  opSUBW = 77;
  opSTRB = 78;
  opLDPXPOST = 79;
  opSET = 80;
  opSTRW = 81;
  opTBZ = 82;
  opB = 83;
  opCMPX = 84;
  opLDRW = 85;
  opBLT = 86;
  opLDPXPRE = 87;
  opANDW = 88;
  opSBFXW = 89;
  opDAIFSET = 90;
  opCCMPXI = 91;
  opORRXI = 92;
  opBGT = 93;
  opLSLXI = 94;
  opUMADDL = 95;
  opANDSXI = 96;
  opEORW = 97;
  opSTPXPRE = 98;
  opLDRHR = 99;
  opBHS = 100;
  opBHI = 101;
  opLDRWR = 102;
  opLDRB = 103;
  opLDPX = 104;
  opANDWI = 105;
  opADDWI = 106;
  opCBNZX = 107;
  opCSELW = 108;
  opEXTRW = 109;
  opADDUXTW = 110;
  opBL = 111;
  opBEQ = 112;
  opSTPX = 113;
  opBNE = 114;
  opSUBX = 115;
  opCMPW = 116;
  opANDXI = 117;
  opSLOW = 118;
  opORRX = 119;
  opEORWI = 120;
  opCSNEGX = 121;
  opBGE = 122;
  opCSINCW = 123;
  opSLOWF = 124;
  opMOVW = 125;
  opLDRX = 126;
  opADDXI = 127;
  atUNDECODED = Int64(0) shl 56;
  atADDX = Int64(1) shl 56;
  atLDRXR = Int64(2) shl 56;
  atANDSW = Int64(3) shl 56;
  atCCMPWI = Int64(4) shl 56;
  atLDRSBWPOST = Int64(5) shl 56;
  atANDX = Int64(6) shl 56;
  atCCMPW = Int64(7) shl 56;
  atSUBSW = Int64(8) shl 56;
  atBICW = Int64(9) shl 56;
  atLDRSW = Int64(10) shl 56;
  atSTRXR = Int64(11) shl 56;
  atMADDX = Int64(12) shl 56;
  atPAGEEND = Int64(13) shl 56;
  atANDSWI = Int64(14) shl 56;
  atBLR = Int64(15) shl 56;
  atCBZW = Int64(16) shl 56;
  atCSELX = Int64(17) shl 56;
  atCSINCX = Int64(18) shl 56;
  atADDW = Int64(19) shl 56;
  atADRX = Int64(20) shl 56;
  atCMPWI = Int64(21) shl 56;
  atCBZX = Int64(22) shl 56;
  atNOP = Int64(23) shl 56;
  atUBFX = Int64(24) shl 56;
  atMOVX = Int64(25) shl 56;
  atLDRBPOST = Int64(26) shl 56;
  atBCOND = Int64(27) shl 56;
  atADDSXTW = Int64(28) shl 56;
  atLSLVW = Int64(29) shl 56;
  atSETHIGH = Int64(30) shl 56;
  atLSLVX = Int64(31) shl 56;
  atBLS = Int64(32) shl 56;
  atLDRBR = Int64(33) shl 56;
  atLDRSBWR = Int64(34) shl 56;
  atSTRQ = Int64(35) shl 56;
  atBLE = Int64(36) shl 56;
  atLDRQ = Int64(37) shl 56;
  atORRWI = Int64(38) shl 56;
  atMOVK = Int64(39) shl 56;
  atCMPXI = Int64(40) shl 56;
  atCBNZW = Int64(41) shl 56;
  atSTRBR = Int64(42) shl 56;
  atSXTW = Int64(43) shl 56;
  atMRSREG = Int64(44) shl 56;
  atLDRSBXR = Int64(45) shl 56;
  atSUBXL = Int64(46) shl 56;
  atSUBSWI = Int64(47) shl 56;
  atCCMPX = Int64(48) shl 56;
  atLSLWI = Int64(49) shl 56;
  atANDSX = Int64(50) shl 56;
  atSUBSXI = Int64(51) shl 56;
  atLDRH = Int64(52) shl 56;
  atSTRH = Int64(53) shl 56;
  atTBNZ = Int64(54) shl 56;
  atBLO = Int64(55) shl 56;
  atORRW = Int64(56) shl 56;
  atSUBSX = Int64(57) shl 56;
  atMSRDAIF = Int64(58) shl 56;
  atADDWL = Int64(59) shl 56;
  atSLOWB = Int64(60) shl 56;
  atSETW = Int64(61) shl 56;
  atSBFXX = Int64(62) shl 56;
  atSTPW = Int64(63) shl 56;
  atLDPW = Int64(64) shl 56;
  atLSRVX = Int64(65) shl 56;
  atBR = Int64(66) shl 56;
  atSTRX = Int64(67) shl 56;
  atADDXL = Int64(68) shl 56;
  atEORX = Int64(69) shl 56;
  atDAIFCLR = Int64(70) shl 56;
  atSTRBPOST = Int64(71) shl 56;
  atSVC = Int64(72) shl 56;
  atEORXI = Int64(73) shl 56;
  atLSRVW = Int64(74) shl 56;
  atMOVKW = Int64(75) shl 56;
  atUBFIZ = Int64(76) shl 56;
  atSUBW = Int64(77) shl 56;
  atSTRB = Int64(78) shl 56;
  atLDPXPOST = Int64(79) shl 56;
  atSET = Int64(80) shl 56;
  atSTRW = Int64(81) shl 56;
  atTBZ = Int64(82) shl 56;
  atB = Int64(83) shl 56;
  atCMPX = Int64(84) shl 56;
  atLDRW = Int64(85) shl 56;
  atBLT = Int64(86) shl 56;
  atLDPXPRE = Int64(87) shl 56;
  atANDW = Int64(88) shl 56;
  atSBFXW = Int64(89) shl 56;
  atDAIFSET = Int64(90) shl 56;
  atCCMPXI = Int64(91) shl 56;
  atORRXI = Int64(92) shl 56;
  atBGT = Int64(93) shl 56;
  atLSLXI = Int64(94) shl 56;
  atUMADDL = Int64(95) shl 56;
  atANDSXI = Int64(96) shl 56;
  atEORW = Int64(97) shl 56;
  atSTPXPRE = Int64(98) shl 56;
  atLDRHR = Int64(99) shl 56;
  atBHS = Int64(100) shl 56;
  atBHI = Int64(101) shl 56;
  atLDRWR = Int64(102) shl 56;
  atLDRB = Int64(103) shl 56;
  atLDPX = Int64(104) shl 56;
  atANDWI = Int64(105) shl 56;
  atADDWI = Int64(106) shl 56;
  atCBNZX = Int64(107) shl 56;
  atCSELW = Int64(108) shl 56;
  atEXTRW = Int64(109) shl 56;
  atADDUXTW = Int64(110) shl 56;
  atBL = Int64(111) shl 56;
  atBEQ = Int64(112) shl 56;
  atSTPX = Int64(113) shl 56;
  atBNE = Int64(114) shl 56;
  atSUBX = Int64(115) shl 56;
  atCMPW = Int64(116) shl 56;
  atANDXI = Int64(117) shl 56;
  atSLOW = Int64(118) shl 56;
  atORRX = Int64(119) shl 56;
  atEORWI = Int64(120) shl 56;
  atCSNEGX = Int64(121) shl 56;
  atBGE = Int64(122) shl 56;
  atCSINCW = Int64(123) shl 56;
  atSLOWF = Int64(124) shl 56;
  atMOVW = Int64(125) shl 56;
  atLDRX = Int64(126) shl 56;
  atADDXI = Int64(127) shl 56;
  // The numbers here of the operations of Arm.Cpu
  FromUser: array[0..123] of Int64 = (
    atUNDECODED,
    atLDPX,
    atSTPX,
    atSTPW,
    atCCMPWI,
    atANDSW,
    atEORWI,
    atEORX,
    atLSRVW,
    atEXTRW,
    atADDW,
    atSUBXL,
    atBICW,
    atLDRQ,
    atLDRXR,
    atLDRHR,
    atCSELW,
    atMADDX,
    atCMPW,
    atSTRBR,
    atLDPXPRE,
    atMOVK,
    atSETHIGH,
    atSET,
    atADDXI,
    atSTRX,
    atBR,
    atSLOWF,
    atPAGEEND,
    atLSLVX,
    atSTRXR,
    atSTRW,
    atADDWI,
    atUBFX,
    atSUBX,
    atANDSWI,
    atSLOWB,
    atBLR,
    atORRXI,
    atUBFIZ,
    atEORW,
    atANDX,
    atSUBSX,
    atBLT,
    atSXTW,
    atSUBSXI,
    atCSINCX,
    atNOP,
    atB,
    atLDRW,
    atBLO,
    atBLE,
    atBGT,
    atLDRBR,
    atBNE,
    atBL,
    atMOVW,
    atSBFXX,
    atCSNEGX,
    atBGE,
    atCCMPW,
    atMOVKW,
    atANDW,
    0,
    atCMPX,
    atSTRH,
    atLDRH,
    atLSRVX,
    atSETW,
    atLDPW,
    atLSLVW,
    atSTRB,
    atCBZW,
    atLDRB,
    atCBNZX,
    atCSELX,
    atADDXL,
    atANDWI,
    atBEQ,
    atCMPXI,
    atLDRX,
    atSTRBPOST,
    atSBFXW,
    atORRWI,
    atCCMPX,
    atCCMPXI,
    atLSLWI,
    atLDRSBWPOST,
    atADDUXTW,
    atLDRSBXR,
    atADDWL,
    atANDSX,
    atLDRSW,
    atBCOND,
    atSVC,
    atADDSXTW,
    atSUBSW,
    atLDRBPOST,
    atCSINCW,
    atCBNZW,
    atANDXI,
    atBHS,
    atCMPWI,
    atTBNZ,
    atUMADDL,
    atSUBSWI,
    atSTRQ,
    atCBZX,
    atSLOW,
    atMOVX,
    atLDPXPOST,
    atSUBW,
    atORRX,
    atEORXI,
    atLDRSBWR,
    atANDSXI,
    atORRW,
    atSTPXPRE,
    atBLS,
    atADDX,
    atBHI,
    atLSLXI,
    atTBZ,
    atLDRWR
  );
// </generated numbers>
{$IFDEF COUNT_OPS}
  // <generated names>
  OpNames =
      'UNDECODED ADDX LDRXR ANDSW CCMPWI LDRSBWPOST ANDX CCMPW SUBSW BICW LDRSW STRXR MADDX PAGEEND ANDSWI BLR CBZW CSELX CSINCX ADDW ADRX CMPWI CBZX NOP UBFX MOVX LDRBPOST BCOND ADDSXTW LSLVW SETHIGH LSLVX BLS LDRBR LDRSBWR STRQ BLE LDRQ ORRWI MOVK CMPXI CBNZW STRBR SXTW MRSREG LDRSBXR SUBXL SUBSWI CCMPX LSLWI ANDSX SUBSXI LDRH STRH TBNZ BLO ORRW SUBSX MSRDAIF ADDWL SLOWB SETW SBFXX STPW LDPW LSRVX BR STRX ADDXL EORX DAIFCLR STRBPOST SVC EORXI LSRVW MOVKW UBFIZ SUBW STRB LDPXPOST SET STRW TBZ B CMPX LDRW BLT LDPXPRE ANDW SBFXW DAIFSET CCMPXI ORRXI BGT LSLXI UMADDL ANDSXI EORW STPXPRE LDRHR BHS BHI LDRWR LDRB LDPX ANDWI ADDWI CBNZX CSELW EXTRW ADDUXTW BL BEQ STPX BNE SUBX CMPW ANDXI SLOW ORRX EORWI CSNEGX BGE CSINCW SLOWF MOVW LDRX ADDXI';
// </generated names>
{$ENDIF}

{$IFDEF COUNT_OPS}
function OperationNames: string;
begin
  Result := OpNames;
end;

procedure CountSlow(W: Int64);
begin
  var Count: Int64;
  if not SlowWords.TryGetValue(W, Count) then
    Count := 0;
  SlowWords.AddOrSetValue(W, Count + 1);
end;
{$ENDIF}

{ The machine }

constructor TMachine.Create(ARamSize: Integer);
begin
  FDevices := TDevices.Create;
  FMemory := TSystemMemory.Create(ARamSize, FDevices);
  inherited Create(FMemory);
  SetLength(FSys, RegisterCount);
  SetLength(FIsPlain, RegisterCount);
  SetLength(FIsFixed, RegisterCount);
  SetLength(FZeros, 512);
  SetLength(FPattern, 512);
  SetLength(FSource, 4112);
  SetLength(FTarget, 4112);
  SetUp;
  PC := RamBase;
end;

procedure TMachine.Define(const Registers: array of Integer);
begin
  for var R in Registers do
    FIsPlain[R] := True;
end;

procedure TMachine.SetFixed(Number: Integer; Value: Int64);
begin
  FSys[Number] := Value;
  FIsPlain[Number] := True;
  FIsFixed[Number] := True;
end;

procedure TMachine.SetUp;
begin
  FLevel := 1;
  FUsesOwnStack := True;
  FSys[SysDaif] := $3C0;

  // The debug registers do nothing
  for var I := 0 to $3FFF do
    FIsPlain[I] := True;
  SetFixed(SysOsLockStatus, 0);
  // The identification registers: a feature that is not named here is not there
  for var I := $4000 to $4047 do
    SetFixed(I, 0);
  SetFixed(SysMidr, $000F0510);
  SetFixed(SysMpidr, $80000000);
  SetFixed(SysPfr0, $11); // EL1 and EL0 in AArch64 only; floating point and Advanced SIMD
  SetFixed(SysDfr0, $6); // the debug architecture of Armv8.0
  SetFixed(SysIsar0, $210000); // the atomic instructions and CRC-32
  SetFixed(SysIsar2, $10000); // the instructions that copy and set memory
  SetFixed(SysMmfr0, $0F000002); // physical addresses of 40 bits; pages of 4 KiB only
  SetFixed($4800, 0); // CCSIDR_EL1
  SetFixed($4801, 0); // CLIDR_EL1: no caches
  SetFixed($4807, 0); // AIDR_EL1
  FIsPlain[$5000] := True; // CSSELR_EL1
  // Lines of 4 KiB, so that the kernel does little to clean and invalidate; data caches need no
  // cleaning for instructions
  SetFixed(SysCacheType, $944AC00A);
  SetFixed(SysCurrentLevel, 4);
  SetFixed(SysFrequency, CounterFrequency);

  Define([SysControl, $4081, $4082]); // SCTLR_EL1, ACTLR_EL1, CPACR_EL1
  Define([SysTables0, SysTables1, SysTranslation]);
  Define([SysSavedStatus, SysReturn, SysUserStack]);
  Define([$4288, $4289, SysSyndrome, SysFaultAddress, SysPhysical]); // AFSR0_EL1, AFSR1_EL1
  Define([$4510, $4518, SysVectors, $4681, $4684]); // MAIR, AMAIR, CONTEXTIDR, TPIDR (EL1)
  Define([$4708]); // CNTKCTL_EL1
  Define([$5A20, $5A21, $5E82, $5E83]); // FPCR, FPSR, TPIDR_EL0, TPIDRRO_EL0
end;

function TMachine.Peek(Number: Integer): Int64;
begin
  Result := FSys[Number];
end;

function TMachine.GetInstructionCount: Int64;
begin
  Result := Instructions;
end;

function TMachine.GetRamSize: Integer;
begin
  Result := Integer(FMemory.RamSize);
end;

procedure TMachine.Fail(const Text: string);
begin
  FState := TMachineState.Failed;
  FStopped := True;
  if FFailure = '' then
    FFailure := Format('%s at 0x%x (EL%d)', [Text, PC, FLevel]);
end;

procedure TMachine.Undefined(W: Int64);
begin
  FAsksForFeatures := (W and $FFFFF000) = $D5380000;
  raise EUnimplemented.Create(Format('unimplemented instruction 0x%.8x', [W]));
end;

function TMachine.InstructionAt(Address: Int64): Int64;
begin
  Result := FMemory.InstructionAt(Address);
end;

function TMachine.Decode(W: Int64): Int64;
begin
  var Rd := Integer(W and 31);
  var Target := Rd;
  if Rd = RegZero then
    Target := RegNowhere;
  if (W and $1F000000) = $10000000 then
  begin
    // ADR, ADRP
    var Imm := ((((W shr 5) and $7FFFF) shl 2) or ((W shr 29) and 3)) shl 43;
    Imm := Imm.ShiftRightArithmetic(43);
    if (W and $80000000) <> 0 then
      Imm := Imm shl 12
    else
      Imm := Imm + (PC and 4095);
    if Imm = Int64(Integer(Imm)) then
      Exit(atADRX or Target or ((Imm and Low32) shl 24));
    Exit(atSLOW or W);
  end;
  if (W and $FFF00000) = $D5300000 then
  begin
    // MRS
    var Number := (W shr 5) and $7FFF;
    if (FIsPlain[Number] or (Number = SysDaif)) and (FLevel = 1) or (Number = $5E82) then
      Exit(atMRSREG or Target or (Number shl 24));
    Exit(atSLOWB or W);
  end;
  if FLevel = 1 then
  begin
    if (W and $FFFFF0FF) = $D50340DF then
      Exit(atDAIFSET or (((W shr 8) and 15) shl 30));
    if (W and $FFFFF0FF) = $D50340FF then
      Exit(atDAIFCLR or (((W shr 8) and 15) shl 30));
    if (W and $FFFFFFE0) = $D51B4220 then
      Exit(atMSRDAIF or (Int64(Rd) shl 6));
  end;
  if W = $D503207F then
    Exit(atSLOWB or W); // WFI
  if (W and $FFE0001F) = $D4000001 then
    Exit(atSVC or (((W shr 5) and $FFFF) shl 24));
  // The barriers but CLREX: everything happens in order here
  if ((W and $FFFFF01F) = $D503301F) and ((W and $E0) <> $40) then
    Exit(atNOP);
  if (W and $3F200C00) = $19000400 then
    Exit(atSLOWF or W);
  Result := inherited Decode(W);
  Result := FromUser[Integer(Result shr 56)] or (Result and $FFFFFFFFFFFFFF);
end;

procedure TMachine.RunFor(Count: Int64);
begin
  var Last := Instructions + Count;
  FWaiting := False;
  while (Instructions < Last) and (FState = TMachineState.Running) do
  begin
    FDevices.Advance(Instructions);
    FInterruptLine := FDevices.InterruptLine;
    RunSlice(Last - Instructions);
    if FWaiting then
    begin
      // WFI ends when there is an interrupt, even a masked one
      FDevices.Advance(Instructions);
      if not FDevices.InterruptLine then
        Break;
      FWaiting := False;
    end;
  end;
end;

procedure TMachine.RunSlice(Count: Int64);
begin
  // Locals only in the loop: a register of the VM for each
  var X := Self.X;
  var Sys := FSys;
  var Ram := FMemory.Ram;
  var Slots := FMemory.Slots;
  var Limit := Count;
  var Done: Int64 := 0;
  var Kind := KindFlags;
  var Left: Int64 := 0;
  var Right: Int64 := 0;
  var IsCall := False;
  FStopped := False;
  while (Done < Limit) and not FStopped do
  begin
    if FInterruptLine and (Sys[SysDaif] and DaifInterrupt = 0) then
    begin
      MakeFlags(Kind, Left, Right);
      Kind := KindFlags;
      Enter(VectorInterrupt, PC);
    end;
    {$IFDEF COUNT_OPS}
    OtherCounts[0] := OtherCounts[0] + 1;
    {$ENDIF}
    var Base := PC and -4096;
    var Code: TArray<Int64> := nil;
    try
      if PC and 3 <> 0 then
        raise EGuestFault.Create('misaligned');
      Code := FMemory.CodeOf(PC, atPAGEEND);
    except
      on EGuestAbort do
      begin
        MakeFlags(Kind, Left, Right);
        Kind := KindFlags;
        TakeAbort(True);
        Inc(Done); // an exception in the vectors themselves must end the slice too
        Continue;
      end;
      on EGuestFault do
      begin
        MakeFlags(Kind, Left, Right);
        Kind := KindFlags;
        Sys[SysFaultAddress] := PC;
        Synchronous(ClassMisalignedPC, 0, PC);
        Continue;
      end;
    end;
    var Reads := FMemory.Reads;
    var Writes := FMemory.Writes;
    var Tags := FMemory.FetchTags;
    var Codes := FMemory.FetchCode;
    var UserTag := Int64(4) * (1 - FLevel);
    // The index of the next instruction in the page; K + I instructions have run
    var I := (PC and 4095) shr 2;
    var K := Done - I;
    var Target := NoTarget;
    // What stopped the loop
    var Leave := False;
    var Missed := False;
    var Aborted := False;
    var Unknown: string := '';
    try
      var Op := Code[I];
      while True do
      begin
        while True do
        begin
          // <generated loop>
          I := I + 1;
          if Op >= atSET then
          begin
            if Op >= atBL then
            begin
              if Op >= atLDRX then
              begin
                if Op >= atADDXI then
                begin
                  // ADDXI
                  X[Op and 63] := X[(Op shr 6) and 63] + Integer(Op shr 24);
                  Op := Code[I];
                  Continue;
                end;
                // LDRX
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if A and 7 = 0 then
                begin
                  X[Op and 63] := Ram[(A + Reads[(A shr 12) and Slots]) shr 3];
                  Op := Code[I];
                  Continue;
                end;
                X[Op and 63] := FSpace.Load64(A);
                Op := Code[I];
                Continue;
              end;
              if Op >= atBNE then
              begin
                if Op < atSLOW then
                begin
                  if Op >= atSUBX then
                  begin
                    if Op >= atANDXI then
                    begin
                      // ANDXI
                      X[Op and 63] := X[(Op shr 6) and 63] and Integer(Op shr 24);
                      Op := Code[I];
                      Continue;
                    end;
                    if Op >= atCMPW then
                    begin
                      // CMPW
                      Left := Int64(Integer(X[(Op shr 6) and 63]));
                      Right := Int64(Integer(X[(Op shr 12) and 63]));
                      Kind := KindNarrow;
                      Op := Code[I];
                      Continue;
                    end;
                    // SUBX
                    X[Op and 63] := X[(Op shr 6) and 63] - X[(Op shr 12) and 63];
                    Op := Code[I];
                    Continue;
                  end;
                  // BNE
                  if Kind <> KindFlags then
                  begin
                    if Left = Right then
                    begin
                      Op := Code[I];
                      Continue;
                    end;
                  end
                  else if Flags and 4 <> 0 then
                  begin
                    Op := Code[I];
                    Continue;
                  end;
                  var Step := Integer(Op shr 24) - 1;
                  I := I + Step;
                  K := K - Step;
                  if (I and -1024 <> 0) or (K + I >= Limit) then
                    Break;
                  Op := Code[I];
                  Continue;
                end;
                if Op < atORRX then
                begin
                  // SLOW
                  PC := Base + (I shl 2) - 4;
                  Slow(Op and Low32);
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atMOVW then
                begin
                  // MOVW
                  X[Op and 63] := X[(Op shr 12) and 63] and Low32;
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atSLOWF then
                begin
                  // SLOWF
                  // It reads or sets the flags
                  if Kind <> KindFlags then
                  begin
                    MakeFlags(Kind, Left, Right);
                    Kind := KindFlags;
                  end;
                  PC := Base + (I shl 2) - 4;
                  Slow(Op and Low32);
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atCSINCW then
                begin
                  // CSINCW
                  if Holds(Integer(Op shr 24), Kind, Left, Right) then
                    X[Op and 63] := X[(Op shr 6) and 63] and Low32
                  else
                    X[Op and 63] := (X[(Op shr 12) and 63] + 1) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atEORWI then
                begin
                  if Op >= atCSNEGX then
                  begin
                    if Op >= atBGE then
                    begin
                      // BGE
                      if Kind >= KindWide then
                      begin
                        if Left < Right then
                        begin
                          Op := Code[I];
                          Continue;
                        end;
                      end
                      else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
                      begin
                        Op := Code[I];
                        Continue;
                      end;
                      var Step := Integer(Op shr 24) - 1;
                      I := I + Step;
                      K := K - Step;
                      if (I and -1024 <> 0) or (K + I >= Limit) then
                        Break;
                      Op := Code[I];
                      Continue;
                    end;
                    // CSNEGX
                    if Holds(Integer(Op shr 24), Kind, Left, Right) then
                      X[Op and 63] := X[(Op shr 6) and 63]
                    else
                      X[Op and 63] := -X[(Op shr 12) and 63];
                    Op := Code[I];
                    Continue;
                  end;
                  // EORWI
                  X[Op and 63] := (X[(Op shr 6) and 63] xor Integer(Op shr 24)) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                // ORRX
                X[Op and 63] := X[(Op shr 6) and 63] or X[(Op shr 12) and 63];
                Op := Code[I];
                Continue;
              end;
              if Op >= atSTPX then
              begin
                // STPX
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if (A and 7 = 0) and (A and 4095 <> 4088) then
                begin
                  var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                  Ram[At] := X[Op and 63];
                  Ram[At + 1] := X[(Op shr 12) and 63];
                  Op := Code[I];
                  Continue;
                end;
                PC := Base + (I shl 2) - 4;
                Slow(InstructionAt(PC));
                Op := Code[I];
                Continue;
              end;
              if Op >= atBEQ then
              begin
                // BEQ
                if Kind <> KindFlags then
                begin
                  if Left <> Right then
                  begin
                    Op := Code[I];
                    Continue;
                  end;
                end
                else if Flags and 4 = 0 then
                begin
                  Op := Code[I];
                  Continue;
                end;
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              // BL
              X[30] := Base + (I shl 2);
              var Step := Integer(Op shr 24) - 1;
              I := I + Step;
              K := K - Step;
              if (I and -1024 <> 0) or (K + I >= Limit) then
                Break;
              Op := Code[I];
              Continue;
            end;
            if Op >= atSTPXPRE then
            begin
              if Op >= atLDPX then
              begin
                if Op >= atANDWI then
                begin
                  if Op >= atADDWI then
                  begin
                    if Op >= atCBNZX then
                    begin
                      if Op >= atCSELW then
                      begin
                        if Op >= atEXTRW then
                        begin
                          if Op >= atADDUXTW then
                          begin
                            // ADDUXTW
                            X[Op and 63] := X[(Op shr 6) and 63] +
                                ((X[(Op shr 12) and 63] and Low32) shl Integer(Op shr 24));
                            Op := Code[I];
                            Continue;
                          end;
                          // EXTRW
                          X[Op and 63] := ((X[(Op shr 12) and 63] and Low32) shr
                              Integer(Op shr 24) or
                              (X[(Op shr 6) and 63] shl (32 - Integer(Op shr 24)))) and Low32;
                          Op := Code[I];
                          Continue;
                        end;
                        // CSELW
                        if Holds(Integer(Op shr 24), Kind, Left, Right) then
                          X[Op and 63] := X[(Op shr 6) and 63] and Low32
                        else
                          X[Op and 63] := X[(Op shr 12) and 63] and Low32;
                        Op := Code[I];
                        Continue;
                      end;
                      // CBNZX
                      if X[(Op shr 6) and 63] <> 0 then
                      begin
                        var Step := Integer(Op shr 24) - 1;
                        I := I + Step;
                        K := K - Step;
                        if (I and -1024 <> 0) or (K + I >= Limit) then
                          Break;
                        Op := Code[I];
                        Continue;
                      end;
                      Op := Code[I];
                      Continue;
                    end;
                    // ADDWI
                    X[Op and 63] := (X[(Op shr 6) and 63] + Integer(Op shr 24)) and Low32;
                    Op := Code[I];
                    Continue;
                  end;
                  // ANDWI
                  X[Op and 63] := X[(Op shr 6) and 63] and Integer(Op shr 24) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                // LDPX
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if (A and 7 = 0) and (A and 4095 <> 4088) then
                begin
                  var At := (A + Reads[(A shr 12) and Slots]) shr 3;
                  X[Op and 63] := Ram[At];
                  X[(Op shr 12) and 63] := Ram[At + 1];
                  Op := Code[I];
                  Continue;
                end;
                PC := Base + (I shl 2) - 4;
                Slow(InstructionAt(PC));
                Op := Code[I];
                Continue;
              end;
              if Op >= atBHI then
              begin
                if Op >= atLDRWR then
                begin
                  if Op >= atLDRB then
                  begin
                    // LDRB
                    var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                    X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr
                        ((A and 7) shl 3)) and 255;
                    Op := Code[I];
                    Continue;
                  end;
                  // LDRWR
                  var A := X[(Op shr 6) and 63] + (X[(Op shr 12) and 63] shl Integer(Op shr 24));
                  if A and 3 = 0 then
                  begin
                    X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr
                        ((A and 4) shl 3)) and Low32;
                    Op := Code[I];
                    Continue;
                  end;
                  X[Op and 63] := FSpace.Load32(A);
                  Op := Code[I];
                  Continue;
                end;
                // BHI
                if Kind >= KindWide then
                begin
                  if UInt64(Left) <= UInt64(Right) then
                  begin
                    Op := Code[I];
                    Continue;
                  end;
                end
                else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
                begin
                  Op := Code[I];
                  Continue;
                end;
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              if Op >= atBHS then
              begin
                // BHS
                if Kind >= KindWide then
                begin
                  if UInt64(Left) < UInt64(Right) then
                  begin
                    Op := Code[I];
                    Continue;
                  end;
                end
                else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
                begin
                  Op := Code[I];
                  Continue;
                end;
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              if Op >= atLDRHR then
              begin
                // LDRHR
                var A := X[(Op shr 6) and 63] + (X[(Op shr 12) and 63] shl Integer(Op shr 24));
                if A and 1 = 0 then
                begin
                  X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr
                      ((A and 6) shl 3)) and $FFFF;
                  Op := Code[I];
                  Continue;
                end;
                X[Op and 63] := FSpace.Load16(A);
                Op := Code[I];
                Continue;
              end;
              // STPXPRE
              var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
              if (A and 7 = 0) and (A and 4095 <> 4088) then
              begin
                var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                Ram[At] := X[Op and 63];
                Ram[At + 1] := X[(Op shr 12) and 63];
                X[(Op shr 6) and 63] := A;
                Op := Code[I];
                Continue;
              end;
              PC := Base + (I shl 2) - 4;
              Slow(InstructionAt(PC));
              Op := Code[I];
              Continue;
            end;
            if Op < atCMPX then
            begin
              if Op >= atSTRW then
              begin
                if Op >= atB then
                begin
                  // B
                  var Step := Integer(Op shr 24) - 1;
                  I := I + Step;
                  K := K - Step;
                  if (I and -1024 <> 0) or (K + I >= Limit) then
                    Break;
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atTBZ then
                begin
                  // TBZ
                  if (X[(Op shr 6) and 63] shr ((Op shr 12) and 63)) and 1 = 0 then
                  begin
                    var Step := Integer(Op shr 24) - 1;
                    I := I + Step;
                    K := K - Step;
                    if (I and -1024 <> 0) or (K + I >= Limit) then
                      Break;
                    Op := Code[I];
                    Continue;
                  end;
                  Op := Code[I];
                  Continue;
                end;
                // STRW
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if A and 3 = 0 then
                begin
                  var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                  var Shift := (A and 4) shl 3;
                  Ram[At] := (Ram[At] and not (Int64(Low32) shl Shift)) or
                      ((X[Op and 63] and Low32) shl Shift);
                  Op := Code[I];
                  Continue;
                end;
                FSpace.Store32(A, X[Op and 63]);
                Op := Code[I];
                Continue;
              end;
              // SET
              X[Op and 63] := Integer(Op shr 24);
              Op := Code[I];
              Continue;
            end;
            if Op < atLDRW then
            begin
              // CMPX
              Left := X[(Op shr 6) and 63];
              Right := X[(Op shr 12) and 63];
              Kind := KindWide;
              Op := Code[I];
              Continue;
            end;
            if Op < atBLT then
            begin
              // LDRW
              var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
              if A and 3 = 0 then
              begin
                X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr
                    ((A and 4) shl 3)) and Low32;
                Op := Code[I];
                Continue;
              end;
              X[Op and 63] := FSpace.Load32(A);
              Op := Code[I];
              Continue;
            end;
            if Op >= atLSLXI then
            begin
              if Op >= atUMADDL then
              begin
                if Op >= atANDSXI then
                begin
                  if Op >= atEORW then
                  begin
                    // EORW
                    X[Op and 63] := (X[(Op shr 6) and 63] xor X[(Op shr 12) and 63]) and Low32;
                    Op := Code[I];
                    Continue;
                  end;
                  // ANDSXI
                  Left := X[(Op shr 6) and 63] and Integer(Op shr 24);
                  Right := 0;
                  Kind := KindLogic;
                  X[Op and 63] := Left;
                  Op := Code[I];
                  Continue;
                end;
                // UMADDL
                X[Op and 63] := X[Integer(Op shr 24)] +
                    (X[(Op shr 6) and 63] and Low32) * (X[(Op shr 12) and 63] and Low32);
                Op := Code[I];
                Continue;
              end;
              // LSLXI
              X[Op and 63] := X[(Op shr 6) and 63] shl Integer(Op shr 24);
              Op := Code[I];
              Continue;
            end;
            if Op >= atBGT then
            begin
              // BGT
              if Kind >= KindWide then
              begin
                if Left <= Right then
                begin
                  Op := Code[I];
                  Continue;
                end;
              end
              else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
              begin
                Op := Code[I];
                Continue;
              end;
              var Step := Integer(Op shr 24) - 1;
              I := I + Step;
              K := K - Step;
              if (I and -1024 <> 0) or (K + I >= Limit) then
                Break;
              Op := Code[I];
              Continue;
            end;
            if Op >= atANDW then
            begin
              if Op >= atCCMPXI then
              begin
                if Op >= atORRXI then
                begin
                  // ORRXI
                  X[Op and 63] := X[(Op shr 6) and 63] or Integer(Op shr 24);
                  Op := Code[I];
                  Continue;
                end;
                // CCMPXI
                if Holds(Integer(Op shr 24) and 15, Kind, Left, Right) then
                begin
                  Left := X[(Op shr 6) and 63];
                  Right := (Op shr 12) and 63;
                  Kind := KindWide;
                end
                else
                begin
                  Flags := Integer(Op shr 24) shr 4;
                  Kind := KindFlags;
                end;
                Op := Code[I];
                Continue;
              end;
              if Op >= atSBFXW then
              begin
                if Op >= atDAIFSET then
                begin
                  // DAIFSET
                  Sys[SysDaif] := Sys[SysDaif] or Integer(Op shr 24);
                  Op := Code[I];
                  Continue;
                end;
                // SBFXW
                X[Op and 63] := (X[(Op shr 6) and 63] shl
                    ((Op shr 12) and 63)).ShiftRightArithmetic(Integer(Op shr 24)) and Low32;
                Op := Code[I];
                Continue;
              end;
              // ANDW
              X[Op and 63] := X[(Op shr 6) and 63] and X[(Op shr 12) and 63] and Low32;
              Op := Code[I];
              Continue;
            end;
            if Op >= atLDPXPRE then
            begin
              // LDPXPRE
              var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
              if (A and 7 = 0) and (A and 4095 <> 4088) then
              begin
                var At := (A + Reads[(A shr 12) and Slots]) shr 3;
                X[Op and 63] := Ram[At];
                X[(Op shr 12) and 63] := Ram[At + 1];
                X[(Op shr 6) and 63] := A;
                Op := Code[I];
                Continue;
              end;
              PC := Base + (I shl 2) - 4;
              Slow(InstructionAt(PC));
              Op := Code[I];
              Continue;
            end;
            // BLT
            if Kind >= KindWide then
            begin
              if Left >= Right then
              begin
                Op := Code[I];
                Continue;
              end;
            end
            else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
            begin
              Op := Code[I];
              Continue;
            end;
            var Step := Integer(Op shr 24) - 1;
            I := I + Step;
            K := K - Step;
            if (I and -1024 <> 0) or (K + I >= Limit) then
              Break;
            Op := Code[I];
            Continue;
          end;
          if Op >= atMOVX then
          begin
            if Op >= atLDRSBXR then
            begin
              if Op >= atSTRX then
              begin
                if Op < atADDXL then
                begin
                  // STRX
                  var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                  if A and 7 = 0 then
                  begin
                    var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                    Ram[At] := X[Op and 63];
                    Op := Code[I];
                    Continue;
                  end;
                  FSpace.Store64(A, X[Op and 63]);
                  Op := Code[I];
                  Continue;
                end;
                if Op < atEORX then
                begin
                  // ADDXL
                  X[Op and 63] := X[(Op shr 6) and 63] +
                      (X[(Op shr 12) and 63] shl Integer(Op shr 24));
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atLDPXPOST then
                begin
                  // LDPXPOST
                  var A := X[(Op shr 6) and 63];
                  if (A and 7 = 0) and (A and 4095 <> 4088) then
                  begin
                    var At := (A + Reads[(A shr 12) and Slots]) shr 3;
                    X[Op and 63] := Ram[At];
                    X[(Op shr 12) and 63] := Ram[At + 1];
                    X[(Op shr 6) and 63] := A + Integer(Op shr 24);
                    Op := Code[I];
                    Continue;
                  end;
                  PC := Base + (I shl 2) - 4;
                  Slow(InstructionAt(PC));
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atSTRB then
                begin
                  // STRB
                  var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                  var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                  var Shift := (A and 7) shl 3;
                  Ram[At] := (Ram[At] and not (Int64(255) shl Shift)) or
                      ((X[Op and 63] and 255) shl Shift);
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atSUBW then
                begin
                  // SUBW
                  X[Op and 63] := (X[(Op shr 6) and 63] - X[(Op shr 12) and 63]) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                if Op < atDAIFCLR then
                begin
                  // EORX
                  X[Op and 63] := X[(Op shr 6) and 63] xor X[(Op shr 12) and 63];
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atUBFIZ then
                begin
                  // UBFIZ
                  X[Op and 63] := (X[(Op shr 6) and 63] and
                      ((Int64(1) shl Integer(Op shr 24)) - 1)) shl ((Op shr 12) and 63);
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atMOVKW then
                begin
                  // MOVKW
                  X[Op and 63] := (X[Op and 63] and Low32 and
                      not (Int64($FFFF) shl ((Op shr 6) and 63))) or
                      (Int64(Integer(Op shr 24)) shl ((Op shr 6) and 63));
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atLSRVW then
                begin
                  // LSRVW
                  X[Op and 63] := (X[(Op shr 6) and 63] and Low32) shr
                      (X[(Op shr 12) and 63] and 31);
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atSTRBPOST then
                begin
                  if Op >= atSVC then
                  begin
                    if Op >= atEORXI then
                    begin
                      // EORXI
                      X[Op and 63] := X[(Op shr 6) and 63] xor Integer(Op shr 24);
                      Op := Code[I];
                      Continue;
                    end;
                    // SVC
                    FCallNumber := Integer(Op shr 24);
                    IsCall := True;
                    Leave := True;
                    Break;
                  end;
                  // STRBPOST
                  var A := X[(Op shr 6) and 63];
                  var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                  var Shift := (A and 7) shl 3;
                  Ram[At] := (Ram[At] and not (Int64(255) shl Shift)) or
                      ((X[Op and 63] and 255) shl Shift);
                  X[(Op shr 6) and 63] := A + Integer(Op shr 24);
                  Op := Code[I];
                  Continue;
                end;
                // DAIFCLR
                Sys[SysDaif] := Sys[SysDaif] and not Integer(Op shr 24);
                if FInterruptLine then
                begin
                  Leave := True;
                  Break;
                end;
                Op := Code[I];
                Continue;
              end;
              if Op >= atBR then
              begin
                // BR
                // BR, RET
                var T := X[(Op shr 6) and 63];
                if (T and -4093 <> Base) or (K + I >= Limit) then
                begin
                  Target := T;
                  Break;
                end;
                var J := (T and 4095) shr 2;
                K := K + I - J;
                I := J;
                Op := Code[I];
                Continue;
              end;
              if Op >= atBLO then
              begin
                if Op >= atSBFXX then
                begin
                  if Op >= atSTPW then
                  begin
                    if Op >= atLSRVX then
                    begin
                      // LSRVX
                      X[Op and 63] := X[(Op shr 6) and 63] shr (X[(Op shr 12) and 63] and 63);
                      Op := Code[I];
                      Continue;
                    end;
                    if Op >= atLDPW then
                    begin
                      // LDPW
                      var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                      if A and 7 = 0 then
                      begin
                        var Both := Ram[(A + Reads[(A shr 12) and Slots]) shr 3];
                        X[Op and 63] := Both and Low32;
                        X[(Op shr 12) and 63] := Both shr 32;
                        Op := Code[I];
                        Continue;
                      end;
                      PC := Base + (I shl 2) - 4;
                      Slow(InstructionAt(PC));
                      Op := Code[I];
                      Continue;
                    end;
                    // STPW
                    var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                    if A and 7 = 0 then
                    begin
                      var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                      Ram[At] := (X[Op and 63] and Low32) or (X[(Op shr 12) and 63] shl 32);
                      Op := Code[I];
                      Continue;
                    end;
                    PC := Base + (I shl 2) - 4;
                    Slow(InstructionAt(PC));
                    Op := Code[I];
                    Continue;
                  end;
                  // SBFXX
                  // SBFM: to the top, (Op shr 12) and 63 bits up, then down
                  X[Op and 63] := (X[(Op shr 6) and 63] shl
                      ((Op shr 12) and 63)).ShiftRightArithmetic(Integer(Op shr 24));
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atORRW then
                begin
                  if Op >= atSETW then
                  begin
                    // SETW
                    X[Op and 63] := Integer(Op shr 24) and Low32;
                    Op := Code[I];
                    Continue;
                  end;
                  if Op >= atADDWL then
                  begin
                    if Op >= atSLOWB then
                    begin
                      // SLOWB
                      // It sets PC
                      if Kind <> KindFlags then
                      begin
                        MakeFlags(Kind, Left, Right);
                        Kind := KindFlags;
                      end;
                      PC := Base + (I shl 2) - 4;
                      FDone := K + I;
                      Branch(Op and Low32);
                      Target := PC;
                      Leave := True;
                      Break;
                    end;
                    // ADDWL
                    X[Op and 63] := (X[(Op shr 6) and 63] +
                        (X[(Op shr 12) and 63] shl Integer(Op shr 24))) and Low32;
                    Op := Code[I];
                    Continue;
                  end;
                  if Op >= atSUBSX then
                  begin
                    if Op >= atMSRDAIF then
                    begin
                      // MSRDAIF
                      Sys[SysDaif] := X[(Op shr 6) and 63] and $3C0;
                      if FInterruptLine then
                      begin
                        Leave := True;
                        Break;
                      end;
                      Op := Code[I];
                      Continue;
                    end;
                    // SUBSX
                    Left := X[(Op shr 6) and 63];
                    Right := X[(Op shr 12) and 63];
                    Kind := KindWide;
                    X[Op and 63] := Left - Right;
                    Op := Code[I];
                    Continue;
                  end;
                  // ORRW
                  X[Op and 63] := (X[(Op shr 6) and 63] or X[(Op shr 12) and 63]) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                // BLO
                if Kind >= KindWide then
                begin
                  if UInt64(Left) >= UInt64(Right) then
                  begin
                    Op := Code[I];
                    Continue;
                  end;
                end
                else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
                begin
                  Op := Code[I];
                  Continue;
                end;
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              if Op >= atTBNZ then
              begin
                // TBNZ
                if (X[(Op shr 6) and 63] shr ((Op shr 12) and 63)) and 1 <> 0 then
                begin
                  var Step := Integer(Op shr 24) - 1;
                  I := I + Step;
                  K := K - Step;
                  if (I and -1024 <> 0) or (K + I >= Limit) then
                    Break;
                  Op := Code[I];
                  Continue;
                end;
                Op := Code[I];
                Continue;
              end;
              if Op >= atLDRH then
              begin
                if Op >= atSTRH then
                begin
                  // STRH
                  var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                  if A and 1 = 0 then
                  begin
                    var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                    var Shift := (A and 6) shl 3;
                    Ram[At] := (Ram[At] and not (Int64($FFFF) shl Shift)) or
                        ((X[Op and 63] and $FFFF) shl Shift);
                    Op := Code[I];
                    Continue;
                  end;
                  FSpace.Store16(A, X[Op and 63]);
                  Op := Code[I];
                  Continue;
                end;
                // LDRH
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if A and 1 = 0 then
                begin
                  X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr
                      ((A and 6) shl 3)) and $FFFF;
                  Op := Code[I];
                  Continue;
                end;
                X[Op and 63] := FSpace.Load16(A);
                Op := Code[I];
                Continue;
              end;
              if Op >= atSUBSXI then
              begin
                // SUBSXI
                Left := X[(Op shr 6) and 63];
                Right := Integer(Op shr 24);
                Kind := KindWide;
                X[Op and 63] := Left - Right;
                Op := Code[I];
                Continue;
              end;
              if Op >= atCCMPX then
              begin
                if Op >= atLSLWI then
                begin
                  if Op >= atANDSX then
                  begin
                    // ANDSX
                    Left := X[(Op shr 6) and 63] and X[(Op shr 12) and 63];
                    Right := 0;
                    Kind := KindLogic;
                    X[Op and 63] := Left;
                    Op := Code[I];
                    Continue;
                  end;
                  // LSLWI
                  X[Op and 63] := (X[(Op shr 6) and 63] shl Integer(Op shr 24)) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                // CCMPX
                // The lower half of the immediate: the condition; the upper: what the flags are if it does not hold
                if Holds(Integer(Op shr 24) and 15, Kind, Left, Right) then
                begin
                  Left := X[(Op shr 6) and 63];
                  Right := X[(Op shr 12) and 63];
                  Kind := KindWide;
                end
                else
                begin
                  Flags := Integer(Op shr 24) shr 4;
                  Kind := KindFlags;
                end;
                Op := Code[I];
                Continue;
              end;
              if Op >= atSUBSWI then
              begin
                // SUBSWI
                Left := Int64(Integer(X[(Op shr 6) and 63]));
                Right := Integer(Op shr 24);
                Kind := KindNarrow;
                X[Op and 63] := (Left - Right) and Low32;
                Op := Code[I];
                Continue;
              end;
              if Op >= atSUBXL then
              begin
                // SUBXL
                X[Op and 63] := X[(Op shr 6) and 63] -
                    (X[(Op shr 12) and 63] shl Integer(Op shr 24));
                Op := Code[I];
                Continue;
              end;
              // LDRSBXR
              var A := X[(Op shr 6) and 63] + X[(Op shr 12) and 63];
              X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shl
                  (56 - ((A and 7) shl 3))).ShiftRightArithmetic(56);
              Op := Code[I];
              Continue;
            end;
            if Op < atLDRBPOST then
            begin
              // MOVX
              X[Op and 63] := X[(Op shr 12) and 63];
              Op := Code[I];
              Continue;
            end;
            if Op >= atCMPXI then
            begin
              if Op >= atCBNZW then
              begin
                if Op >= atSTRBR then
                begin
                  if Op >= atMRSREG then
                  begin
                    // MRSREG
                    X[Op and 63] := Sys[Integer(Op shr 24)];
                    Op := Code[I];
                    Continue;
                  end;
                  if Op >= atSXTW then
                  begin
                    // SXTW
                    X[Op and 63] := Int64(Integer(X[(Op shr 6) and 63]));
                    Op := Code[I];
                    Continue;
                  end;
                  // STRBR
                  var A := X[(Op shr 6) and 63] + X[(Op shr 12) and 63];
                  var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                  var Shift := (A and 7) shl 3;
                  Ram[At] := (Ram[At] and not (Int64(255) shl Shift)) or
                      ((X[Op and 63] and 255) shl Shift);
                  Op := Code[I];
                  Continue;
                end;
                // CBNZW
                if X[(Op shr 6) and 63] and Low32 <> 0 then
                begin
                  var Step := Integer(Op shr 24) - 1;
                  I := I + Step;
                  K := K - Step;
                  if (I and -1024 <> 0) or (K + I >= Limit) then
                    Break;
                  Op := Code[I];
                  Continue;
                end;
                Op := Code[I];
                Continue;
              end;
              // CMPXI
              Left := X[(Op shr 6) and 63];
              Right := Integer(Op shr 24);
              Kind := KindWide;
              Op := Code[I];
              Continue;
            end;
            if Op >= atLDRBR then
            begin
              if Op < atLDRSBWR then
              begin
                // LDRBR
                var A := X[(Op shr 6) and 63] + X[(Op shr 12) and 63];
                X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr
                    ((A and 7) shl 3)) and 255;
                Op := Code[I];
                Continue;
              end;
              if Op >= atLDRQ then
              begin
                if Op >= atMOVK then
                begin
                  // MOVK
                  // (Op shr 6) and 63 is the shift
                  X[Op and 63] := (X[Op and 63] and not (Int64($FFFF) shl ((Op shr 6) and 63))) or
                      (Int64(Integer(Op shr 24)) shl ((Op shr 6) and 63));
                  Op := Code[I];
                  Continue;
                end;
                if Op >= atORRWI then
                begin
                  // ORRWI
                  X[Op and 63] := (X[(Op shr 6) and 63] or Integer(Op shr 24)) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                // LDRQ
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if (A and 7 = 0) and (A and 4095 <> 4088) then
                begin
                  var At := (A + Reads[(A shr 12) and Slots]) shr 3;
                  VLow[Op and 63] := Ram[At];
                  VHigh[Op and 63] := Ram[At + 1];
                  Op := Code[I];
                  Continue;
                end;
                PC := Base + (I shl 2) - 4;
                Slow(InstructionAt(PC));
                Op := Code[I];
                Continue;
              end;
              if Op >= atBLE then
              begin
                // BLE
                if Kind >= KindWide then
                begin
                  if Left > Right then
                  begin
                    Op := Code[I];
                    Continue;
                  end;
                end
                else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
                begin
                  Op := Code[I];
                  Continue;
                end;
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              if Op >= atSTRQ then
              begin
                // STRQ
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if (A and 7 = 0) and (A and 4095 <> 4088) then
                begin
                  var At := (A + Writes[(A shr 12) and Slots]) shr 3;
                  Ram[At] := VLow[Op and 63];
                  Ram[At + 1] := VHigh[Op and 63];
                  Op := Code[I];
                  Continue;
                end;
                PC := Base + (I shl 2) - 4;
                Slow(InstructionAt(PC));
                Op := Code[I];
                Continue;
              end;
              // LDRSBWR
              var A := X[(Op shr 6) and 63] + X[(Op shr 12) and 63];
              X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shl
                  (56 - ((A and 7) shl 3))).ShiftRightArithmetic(56) and Low32;
              Op := Code[I];
              Continue;
            end;
            if Op >= atBLS then
            begin
              // BLS
              if Kind >= KindWide then
              begin
                if UInt64(Left) > UInt64(Right) then
                begin
                  Op := Code[I];
                  Continue;
                end;
              end
              else if not Holds((Op shr 12) and 63, Kind, Left, Right) then
              begin
                Op := Code[I];
                Continue;
              end;
              var Step := Integer(Op shr 24) - 1;
              I := I + Step;
              K := K - Step;
              if (I and -1024 <> 0) or (K + I >= Limit) then
                Break;
              Op := Code[I];
              Continue;
            end;
            if Op >= atSETHIGH then
            begin
              if Op >= atLSLVX then
              begin
                // LSLVX
                X[Op and 63] := X[(Op shr 6) and 63] shl (X[(Op shr 12) and 63] and 63);
                Op := Code[I];
                Continue;
              end;
              // SETHIGH
              // MOVZ, MOVN of a part above the 32 bits of an immediate; (Op shr 12) and 63 is the shift, (Op shr 6) and 63 is 0 or XORs
              X[Op and 63] := (Int64(Integer(Op shr 24)) shl ((Op shr 12) and 63)) xor
                  X[(Op shr 6) and 63];
              Op := Code[I];
              Continue;
            end;
            if Op >= atLSLVW then
            begin
              // LSLVW
              X[Op and 63] := (X[(Op shr 6) and 63] shl (X[(Op shr 12) and 63] and 31)) and Low32;
              Op := Code[I];
              Continue;
            end;
            if Op >= atBCOND then
            begin
              if Op >= atADDSXTW then
              begin
                // ADDSXTW
                X[Op and 63] := X[(Op shr 6) and 63] +
                    (Int64(Integer(X[(Op shr 12) and 63])) shl Integer(Op shr 24));
                Op := Code[I];
                Continue;
              end;
              // BCOND
              if Holds((Op shr 12) and 63, Kind, Left, Right) then
              begin
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              Op := Code[I];
              Continue;
            end;
            // LDRBPOST
            var A := X[(Op shr 6) and 63];
            X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr ((A and 7) shl 3)) and
                255;
            X[(Op shr 6) and 63] := A + Integer(Op shr 24);
            Op := Code[I];
            Continue;
          end;
          if Op >= atCMPWI then
          begin
            if Op >= atCBZX then
            begin
              if Op >= atUBFX then
              begin
                // UBFX
                // LSR, UBFX, UXTB, UXTH: (Op shr 12) and 63 is the shift, the immediate the width
                X[Op and 63] := (X[(Op shr 6) and 63] shr ((Op shr 12) and 63)) and
                    ((Int64(1) shl Integer(Op shr 24)) - 1);
                Op := Code[I];
                Continue;
              end;
              if Op >= atNOP then
              begin
                // NOP
                Op := Code[I];
                Continue;
              end;
              // CBZX
              if X[(Op shr 6) and 63] = 0 then
              begin
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              Op := Code[I];
              Continue;
            end;
            // CMPWI
            Left := Int64(Integer(X[(Op shr 6) and 63]));
            Right := Integer(Op shr 24);
            Kind := KindNarrow;
            Op := Code[I];
            Continue;
          end;
          if Op >= atMADDX then
          begin
            if Op >= atADRX then
            begin
              // ADRX
              // ADR, ADRP: from the start of the page, which may be mapped at several addresses
              X[Op and 63] := Base + Integer(Op shr 24);
              Op := Code[I];
              Continue;
            end;
            if Op >= atCSELX then
            begin
              if Op >= atCSINCX then
              begin
                if Op >= atADDW then
                begin
                  // ADDW
                  X[Op and 63] := (X[(Op shr 6) and 63] + X[(Op shr 12) and 63]) and Low32;
                  Op := Code[I];
                  Continue;
                end;
                // CSINCX
                if Holds(Integer(Op shr 24), Kind, Left, Right) then
                  X[Op and 63] := X[(Op shr 6) and 63]
                else
                  X[Op and 63] := X[(Op shr 12) and 63] + 1;
                Op := Code[I];
                Continue;
              end;
              // CSELX
              if Holds(Integer(Op shr 24), Kind, Left, Right) then
                X[Op and 63] := X[(Op shr 6) and 63]
              else
                X[Op and 63] := X[(Op shr 12) and 63];
              Op := Code[I];
              Continue;
            end;
            if Op >= atCBZW then
            begin
              // CBZW
              if X[(Op shr 6) and 63] and Low32 = 0 then
              begin
                var Step := Integer(Op shr 24) - 1;
                I := I + Step;
                K := K - Step;
                if (I and -1024 <> 0) or (K + I >= Limit) then
                  Break;
                Op := Code[I];
                Continue;
              end;
              Op := Code[I];
              Continue;
            end;
            if Op >= atPAGEEND then
            begin
              if Op >= atANDSWI then
              begin
                if Op >= atBLR then
                begin
                  // BLR
                  Target := X[(Op shr 6) and 63];
                  X[30] := Base + (I shl 2);
                  Break;
                end;
                // ANDSWI
                Left := Int64(Integer(X[(Op shr 6) and 63] and Integer(Op shr 24)));
                Right := 0;
                Kind := KindLogic;
                X[Op and 63] := Left and Low32;
                Op := Code[I];
                Continue;
              end;
              // PAGEEND
              // Not an instruction: what is behind the last one of the page
              I := 1024;
              Break;
            end;
            // MADDX
            // The immediate is the number of the addend
            X[Op and 63] := X[Integer(Op shr 24)] + X[(Op shr 6) and 63] * X[(Op shr 12) and 63];
            Op := Code[I];
            Continue;
          end;
          if Op < atLDRXR then
          begin
            if Op >= atADDX then
            begin
              // ADDX
              X[Op and 63] := X[(Op shr 6) and 63] + X[(Op shr 12) and 63];
              Op := Code[I];
              Continue;
            end;
            // UNDECODED
            PC := Base + (I shl 2) - 4;
            Code[I - 1] := Decode(InstructionAt(PC));
            I := I - 1;
            Op := Code[I];
            Continue;
          end;
          if Op < atANDSW then
          begin
            // LDRXR
            var A := X[(Op shr 6) and 63] + (X[(Op shr 12) and 63] shl Integer(Op shr 24));
            if A and 7 = 0 then
            begin
              X[Op and 63] := Ram[(A + Reads[(A shr 12) and Slots]) shr 3];
              Op := Code[I];
              Continue;
            end;
            X[Op and 63] := FSpace.Load64(A);
            Op := Code[I];
            Continue;
          end;
          if Op >= atSTRXR then
          begin
            // STRXR
            var A := X[(Op shr 6) and 63] + (X[(Op shr 12) and 63] shl Integer(Op shr 24));
            if A and 7 = 0 then
            begin
              var At := (A + Writes[(A shr 12) and Slots]) shr 3;
              Ram[At] := X[Op and 63];
              Op := Code[I];
              Continue;
            end;
            FSpace.Store64(A, X[Op and 63]);
            Op := Code[I];
            Continue;
          end;
          if Op < atLDRSBWPOST then
          begin
            if Op >= atCCMPWI then
            begin
              // CCMPWI
              if Holds(Integer(Op shr 24) and 15, Kind, Left, Right) then
              begin
                Left := Int64(Integer(X[(Op shr 6) and 63]));
                Right := (Op shr 12) and 63;
                Kind := KindNarrow;
              end
              else
              begin
                Flags := Integer(Op shr 24) shr 4;
                Kind := KindFlags;
              end;
              Op := Code[I];
              Continue;
            end;
            // ANDSW
            Left := Int64(Integer(X[(Op shr 6) and 63] and X[(Op shr 12) and 63]));
            Right := 0;
            Kind := KindLogic;
            X[Op and 63] := Left and Low32;
            Op := Code[I];
            Continue;
          end;
          if Op < atANDX then
          begin
            // LDRSBWPOST
            var A := X[(Op shr 6) and 63];
            X[Op and 63] := (Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shl
                (56 - ((A and 7) shl 3))).ShiftRightArithmetic(56) and Low32;
            X[(Op shr 6) and 63] := A + Integer(Op shr 24);
            Op := Code[I];
            Continue;
          end;
          if Op >= atCCMPW then
          begin
            if Op >= atSUBSW then
            begin
              if Op >= atLDRSW then
              begin
                // LDRSW
                var A := X[(Op shr 6) and 63] + Integer(Op shr 24);
                if A and 3 = 0 then
                begin
                  X[Op and 63] := Int64(
                    Integer(Ram[(A + Reads[(A shr 12) and Slots]) shr 3] shr ((A and 4) shl 3))
                  );
                  Op := Code[I];
                  Continue;
                end;
                X[Op and 63] := Int64(Integer(FSpace.Load32(A)));
                Op := Code[I];
                Continue;
              end;
              if Op >= atBICW then
              begin
                // BICW
                X[Op and 63] := X[(Op shr 6) and 63] and not X[(Op shr 12) and 63] and Low32;
                Op := Code[I];
                Continue;
              end;
              // SUBSW
              Left := Int64(Integer(X[(Op shr 6) and 63]));
              Right := Int64(Integer(X[(Op shr 12) and 63]));
              Kind := KindNarrow;
              X[Op and 63] := (Left - Right) and Low32;
              Op := Code[I];
              Continue;
            end;
            // CCMPW
            if Holds(Integer(Op shr 24) and 15, Kind, Left, Right) then
            begin
              Left := Int64(Integer(X[(Op shr 6) and 63]));
              Right := Int64(Integer(X[(Op shr 12) and 63]));
              Kind := KindNarrow;
            end
            else
            begin
              Flags := Integer(Op shr 24) shr 4;
              Kind := KindFlags;
            end;
            Op := Code[I];
            Continue;
          end;
          // ANDX
          X[Op and 63] := X[(Op shr 6) and 63] and X[(Op shr 12) and 63];
          Op := Code[I];
          Continue;
          // </generated loop>
        end;
        // To another page
        if Target = NoTarget then
          Target := Base + (I shl 2);
        if Leave or (K + I >= Limit) then
          Break;
        var Slot := Integer((Target shr 12) and (FetchSlots - 1));
        if Tags[Slot] <> (Target and -4093) or UserTag then
          Break;
        Code := Codes[Slot];
        Base := Target and -4096;
        K := K + I;
        I := (Target and 4095) shr 2;
        K := K - I;
        Target := NoTarget;
        Op := Code[I];
      end;
    except
      on ERangeError do
        Missed := True;
      on EGuestAbort do
        Aborted := True;
      on E: EUnimplemented do
        Unknown := E.Message;
    end;
    Done := K + I;
    if Missed then
    begin
      {$IFDEF COUNT_OPS}
      OtherCounts[1] := OtherCounts[1] + 1;
      {$ENDIF}
      // A page that the TLB does not have, a device, or no memory at all
      PC := Base + (I shl 2) - 4;
      try
        var W := InstructionAt(PC);
        if ((W shr 25) and 5) <> 4 then
          raise Exception.Create(Format('the instruction loop left an array at 0x%x', [PC]));
        LoadStore(W);
        PC := PC + 4;
        if FMemory.TakeBusUsed then
          FInterruptLine := FDevices.InterruptLine;
      except
        on EGuestAbort do
          Aborted := True;
        on E: EUnimplemented do
          Unknown := E.Message;
      end;
      if not Aborted and (Unknown = '') then
        Continue;
    end;
    if Aborted then
    begin
      PC := Base + (I shl 2) - 4;
      MakeFlags(Kind, Left, Right);
      Kind := KindFlags;
      TakeAbort(False);
    end
    else if Unknown <> '' then
    begin
      PC := Base + (I shl 2) - 4;
      MakeFlags(Kind, Left, Right);
      Kind := KindFlags;
      if FLevel = 1 then
        Fail(Unknown)
      else
      begin
        // The program gets the signal for an illegal instruction, but the kernel answers for the
        // identification registers
        if not FAsksForFeatures then
        begin
          Inc(FUnknownCount);
          FLastUnknown := Unknown;
        end;
        Synchronous(ClassUnknown, 0, PC);
      end;
    end
    else if IsCall then
    begin
      IsCall := False;
      MakeFlags(Kind, Left, Right);
      Kind := KindFlags;
      PC := Base + (I shl 2);
      Synchronous(ClassCall, FCallNumber, PC);
    end
    else
      PC := Target;
  end;
  MakeFlags(Kind, Left, Right);
  Inc(Instructions, Done);
  FDone := 0;
end;

{ Exceptions }

// PSTATE as in SPSR_EL1
function TMachine.Status: Int64;
begin
  Result := (Int64(Flags) shl 28) or FSys[SysDaif] or (FLevel shl 2) or
      (Ord(FUsesOwnStack) and FLevel);
end;

procedure TMachine.SetStatus(Value: Int64);
begin
  var NewLevel := Integer((Value shr 2) and 3);
  var OwnStack := Value and 1 <> 0;
  if (NewLevel > 1) or (Value and $10 <> 0) then
  begin
    Fail(Format('return to the state 0x%x', [Value]));
    Exit;
  end;
  Flags := Integer((Value shr 28) and 15);
  FSys[SysDaif] := Value and $3C0;
  // Which of the two stack pointers is in X
  var HadOwn := (FLevel = 1) and FUsesOwnStack;
  var WantsOwn := (NewLevel = 1) and OwnStack;
  if HadOwn and not WantsOwn then
  begin
    FOtherStack := X[RegSP];
    X[RegSP] := FSys[SysUserStack];
  end
  else if not HadOwn and WantsOwn then
  begin
    FSys[SysUserStack] := X[RegSP];
    X[RegSP] := FOtherStack;
  end;
  FUsesOwnStack := OwnStack or (NewLevel = 0);
  if NewLevel <> FLevel then
  begin
    FLevel := NewLevel;
    FMemory.SetLevel(NewLevel);
  end;
end;

procedure TMachine.Enter(Offset: Integer; Return: Int64);
begin
  {$IFDEF COUNT_OPS}
  OtherCounts[2] := OtherCounts[2] + 1;
  {$ENDIF}
  FSys[SysSavedStatus] := Status;
  FSys[SysReturn] := Return;
  if FLevel = 0 then
    Offset := Offset + VectorFromUser
  else if FUsesOwnStack then
    Offset := Offset + VectorFromKernel
  else
    Offset := Offset + VectorFromKernelSP0;
  SetStatus((Int64(Flags) shl 28) or $3C5);
  Reservation := -1;
  PC := FSys[SysVectors] + Offset;
end;

procedure TMachine.Synchronous(Code: Integer; Details, Return: Int64);
begin
  FSys[SysSyndrome] := (Int64(Code) shl 26) or $2000000 or Details;
  Enter(0, Return);
end;

procedure TMachine.TakeAbort(IsFetch: Boolean);
begin
  FSys[SysFaultAddress] := FMemory.FaultAddress;
  var Code := ClassDataAbort;
  var Details := Int64(FMemory.FaultStatus);
  if IsFetch then
    Code := ClassFetchAbort
  else if FMemory.FaultIsWrite then
    Details := Details or $40;
  Synchronous(Code + FLevel, Details, PC);
end;

{ The system instructions }

procedure TMachine.System(W: Int64);
begin
  var Number := Integer((W shr 5) and $7FFF);
  var Rt := Integer(W and 31);
  if FLevel = 0 then
  begin
    // What a program may do: BRK, the hints, the flags, its registers and the caches
    var IsAllowed := ((W and $FFE0001F) = $D4200000) or ((W and $FFFF0000) = $D5030000) or
        ((W and $FFC00000) = $D5000000) and (Number and $3800 = $1800);
    if not IsAllowed then
      Undefined(W);
  end;

  if (W and $FFF00000) = $D5300000 then
  begin
    var Value := ReadRegister(Number, W);
    if Rt <> 31 then
      X[Rt] := Value;
  end
  else if (W and $FFF00000) = $D5100000 then
    WriteRegister(Number, X[Rt], W)
  else if (W and $FFF80000) = $D5080000 then
    Maintain(Number, X[Rt], W)
  else if (W and $FFF8F01F) = $D500401F then
  begin
    // MSR of an immediate
    var Value := (W shr 8) and 15;
    case Number and $3807 of
      $1806:
        FSys[SysDaif] := FSys[SysDaif] or (Value shl 6);
      $1807:
        FSys[SysDaif] := FSys[SysDaif] and not (Value shl 6);
      $0005:
        SetStatus(Status and -2 or (Value and 1));
    else
      Undefined(W);
    end;
  end
  else if (W and $FFFFF01F) = $D503201F then
  begin
    // The hints
    if (W = $D503207F) and (FLevel = 1) then
    begin
      FWaiting := True;
      FStopped := True;
    end;
  end
  else if (W and $FFFFF01F) = $D503301F then
  begin
    if (W and $E0) = $40 then
      Reservation := -1; // CLREX
  end
  else if W = $D69F03E0 then
  begin
    // ERET
    var Return := FSys[SysReturn];
    SetStatus(FSys[SysSavedStatus]);
    Reservation := -1;
    PC := Return - 4;
  end
  else if (W and $FFE0001F) = $D4200000 then
  begin
    Synchronous(ClassBreakpoint, (W shr 5) and $FFFF, PC);
    PC := PC - 4;
  end
  else if (W and $FFE0001F) = $D4000002 then
    FirmwareCall
  else
    Undefined(W);
end;

function TMachine.ReadRegister(Number: Integer; W: Int64): Int64;
begin
  if Number >= SysPhysicalCount then
    FDevices.Advance(Instructions + FDone);
  if (FLevel = 0) and (Number >= SysPhysicalCount) and (Number <> SysVirtualCount) then
    Undefined(W);
  if FIsPlain[Number] then
    Exit(FSys[Number]);
  case Number of
    SysDaif:
      Result := FSys[SysDaif];
    SysFlags:
      Result := Int64(Flags) shl 28;
    SysStackSelect:
      Result := Ord(FUsesOwnStack);
    SysZeroBlock:
      // The blocks of DC ZVA. The C library knows only 64 bytes; the kernel takes any
      if FLevel = 0 then
        Result := 4
      else
        Result := 9;
    SysPhysicalCount, SysVirtualCount:
    begin
      Result := FDevices.Time;
    end;
    SysPhysicalTimer:
      Result := (FDevices.Physical.Compare - FDevices.Time) and Low32;
    SysPhysicalTimer + 1:
    begin
      Result := FDevices.Physical.Control;
      if FDevices.Time >= FDevices.Physical.Compare then
        Result := Result or 4;
    end;
    SysPhysicalTimer + 2:
      Result := FDevices.Physical.Compare;
    SysVirtualTimer:
      Result := (FDevices.Virtual_.Compare - FDevices.Time) and Low32;
    SysVirtualTimer + 1:
    begin
      Result := FDevices.Virtual_.Control;
      if FDevices.Time >= FDevices.Virtual_.Compare then
        Result := Result or 4;
    end;
    SysVirtualTimer + 2:
      Result := FDevices.Virtual_.Compare;
  else
    Result := 0;
    Undefined(W);
  end;
end;

procedure TMachine.WriteRegister(Number: Integer; Value, W: Int64);
begin
  if Number >= SysPhysicalCount then
    FDevices.Advance(Instructions + FDone);
  if (FLevel = 0) and (Number >= SysFrequency) or FIsFixed[Number] then
    Undefined(W);
  case Number of
    SysDaif:
      FSys[SysDaif] := Value and $3C0;
    SysFlags:
      Flags := Integer((Value shr 28) and 15);
    SysStackSelect:
      SetStatus(Status and -2 or (Value and 1));
    SysPhysicalTimer:
      FDevices.Physical.Compare := FDevices.Time + Integer(Value);
    SysPhysicalTimer + 1:
      FDevices.Physical.Control := Integer(Value and 3);
    SysPhysicalTimer + 2:
      FDevices.Physical.Compare := Value;
    SysVirtualTimer:
      FDevices.Virtual_.Compare := FDevices.Time + Integer(Value);
    SysVirtualTimer + 1:
      FDevices.Virtual_.Control := Integer(Value and 3);
    SysVirtualTimer + 2:
      FDevices.Virtual_.Compare := Value;
  else
    if not FIsPlain[Number] then
      Undefined(W);
    FSys[Number] := Value;
    if (Number = SysTables0) or (Number = SysTables1) then
      FMemory.SetTables(FSys[SysTables0], FSys[SysTables1])
    else if (Number = SysControl) or (Number = SysTranslation) then
      FollowControl;
    Exit;
  end;
  if Number >= SysFrequency then
    FInterruptLine := FDevices.InterruptLine;
end;

procedure TMachine.FollowControl;
begin
  FMemory.SetControl(FSys[SysControl] and 1 <> 0, FSys[SysTranslation]);
end;

// SYS: the caches, the address translation and the TLB
procedure TMachine.Maintain(Number: Integer; Value, W: Int64);
begin
  var Group := Number and $3F80; // op1 and CRn, with the bit of op0 for SYSL left out
  var Kind := Number and $7F;
  if (Group = $1B80) and (Kind = $21) then
  begin
    // DC ZVA
    if FLevel = 0 then
      ZeroBlock(Value)
    else
      ZeroSystemBlock(Value);
  end
  else if (Group = $1B80) and (Kind = $29) then
    FMemory.DropCode(Value) // IC IVAU
  else if (Group = $0380) and ((Kind = $08) or (Kind = $28)) then
    FMemory.DropAllCode // IC IALLUIS, IC IALLU
  else if (Group = $0380) and (Kind and $7C = $40) then
  begin
    // AT S1E1R, S1E1W, S1E0R, S1E0W
    if Kind and 2 <> 0 then
      FMemory.UserRights(True);
    try
      try
        FSys[SysPhysical] := (FMemory.Translate(Value, Kind and 1) and $FFFFFFFFF000) or $800;
      except
        on EGuestAbort do
          FSys[SysPhysical] := $801 or (Int64(FMemory.FaultStatus) shl 1);
      end;
    finally
      if Kind and 2 <> 0 then
        FMemory.UserRights(False);
    end;
  end
  else if ((Group = $0380) or (Group = $1B80)) and (Kind >= $30) then
    // DC: there are no caches
  else if (Group = $0400) and (FLevel = 1) then
    FlushFor(Kind, Value, W)
  else
    Undefined(W);
end;

// TLBI. The ASIDs do not matter: only the pages of the current address space are kept
procedure TMachine.FlushFor(Number: Integer; Value, W: Int64);
begin
  var Scope := Number shr 3; // CRm
  if (Scope <> 3) and (Scope <> 7) and (Scope <> 1) then
    Undefined(W);
  case Number and 7 of
    0:
      FMemory.FlushAll; // VMALLE1
    2:
      FMemory.FlushLocal; // ASIDE1
    1, 3, 5, 7:
      // VAE1, VAAE1, VALE1, VAALE1
      FMemory.FlushAddress((Value shl 20).ShiftRightArithmetic(8));
  else
    Undefined(W);
  end;
end;

// HVC: the firmware interface for the power (PSCI)
procedure TMachine.FirmwareCall;
const
  NotSupported = -1;
begin
  var Answer: Int64 := NotSupported;
  case X[0] and Low32 of
    $84000000:
      Answer := $10000; // PSCI_VERSION: 1.0
    $84000006:
      Answer := 2; // MIGRATE_INFO_TYPE: nothing to migrate
    $84000008:
    begin
      FState := TMachineState.PoweredOff;
      FStopped := True;
    end;
    $84000009:
    begin
      FState := TMachineState.Rebooting;
      FStopped := True;
    end;
    $8400000A:
      // PSCI_FEATURES
      case X[1] and Low32 of
        $84000000, $84000006, $84000008, $84000009, $8400000A:
          Answer := 0;
      end;
  end;
  X[0] := Answer;
end;

{ Copying and setting memory. They work on parts within a page, so that a missing page leaves the
  registers at the bytes that remain }

// Source and Target are offsets in the RAM
procedure TMachine.CopyBytes(Source, Target: Int64; Count: Integer);
begin
  var Ram := FMemory.Ram;
  if (Source or Target or Count) and 7 = 0 then
  begin
    TArray.Copy<Int64>(Ram, Ram, Integer(Source shr 3), Integer(Target shr 3), Count shr 3);
    Exit;
  end;
  var First := Integer(Source shr 3);
  var Skip := Integer(Source and 7);
  ArrayToBytes(Ram, First, (Skip + Count + 7) shr 3, FSource, 0);
  First := Integer(Target shr 3);
  var Before := Integer(Target and 7);
  var Words := (Before + Count + 7) shr 3;
  // The bytes around the target stay
  ArrayToBytes(Ram, First, 1, FTarget, 0);
  ArrayToBytes(Ram, First + Words - 1, 1, FTarget, (Words - 1) * 8);
  TArray.Copy<Byte>(FSource, FTarget, Skip, Before, Count);
  BytesToArray(FTarget, 0, Ram, First, Words);
end;

procedure TMachine.FillBytes(Target: Int64; Count: Integer; Value: Int64);
begin
  var Ram := FMemory.Ram;
  var First := Integer(Target shr 3);
  var Before := Integer(Target and 7);
  var Bytes := Before + Count;
  var Words := (Bytes + 7) shr 3;
  if Value <> FPatternValue then
  begin
    FPatternValue := Value;
    for var I := 0 to High(FPattern) do
      FPattern[I] := Value;
  end;
  var Head := Ram[First];
  var Tail := Ram[First + Words - 1];
  TArray.Copy<Int64>(FPattern, Ram, 0, First, Words);
  // The bytes around the target stay
  if Before <> 0 then
  begin
    var Mask := (Int64(1) shl (Before * 8)) - 1;
    Ram[First] := (Ram[First] and not Mask) or (Head and Mask);
  end;
  if Bytes and 7 <> 0 then
  begin
    var Mask := (Int64(1) shl ((Bytes and 7) * 8)) - 1;
    Ram[First + Words - 1] := (Ram[First + Words - 1] and Mask) or (Tail and not Mask);
  end;
end;

// DC ZVA of the kernel: 2 KiB
procedure TMachine.ZeroSystemBlock(Address: Int64);
begin
  var Offset: Int64;
  FMemory.Chunk(Address and -2048, AccessWrite, Offset);
  var Ram := FMemory.Ram;
  TArray.Copy<Int64>(FZeros, Ram, 0, Integer(Offset shr 3), 256);
end;

procedure TMachine.MemoryCopy(W: Int64);
begin
  if (W shr 22) and 3 = 3 then
    FillMemory(W)
  else
    CopyMemory(W);
end;

// CPYP, CPYM and CPYE, and CPYFP to CPYFE, which go forward only. The first of the three says how
// the registers are used (option B of the architecture: they are those of the bytes that remain),
// the second does all the work
procedure TMachine.CopyMemory(W: Int64);
begin
  var Rd := Integer(W and 31);
  var Rn := Integer((W shr 5) and 31);
  var Rs := Integer((W shr 16) and 31);
  var Options := (W shr 12) and 15;
  var Stage := (W shr 22) and 3;
  if Stage = 2 then
    Exit;
  if Stage = 0 then
  begin
    Flags := 2;
    var Distance := X[Rd] - X[Rs];
    if ((W shr 26) and 1 <> 0) and (Distance > 0) and (Distance < X[Rn]) then
    begin
      // Backwards: the registers are at the end
      Flags := 10;
      X[Rd] := X[Rd] + X[Rn];
      X[Rs] := X[Rs] + X[Rn];
    end;
    Exit;
  end;
  var IsBackward := Flags and 8 <> 0;
  while X[Rn] <> 0 do
  begin
    // The last byte of the part when it goes backwards, else the first one
    var Source := X[Rs];
    var Target := X[Rd];
    if IsBackward then
    begin
      Dec(Source);
      Dec(Target);
    end;
    var SourceAt: Int64;
    var TargetAt: Int64;
    if Options and 2 <> 0 then
      FMemory.UserRights(True);
    try
      FMemory.Chunk(Source, AccessRead, SourceAt);
    finally
      if Options and 2 <> 0 then
        FMemory.UserRights(False);
    end;
    if Options and 1 <> 0 then
      FMemory.UserRights(True);
    try
      FMemory.Chunk(Target, AccessWrite, TargetAt);
    finally
      if Options and 1 <> 0 then
        FMemory.UserRights(False);
    end;
    var Count: Int64;
    if IsBackward then
    begin
      Count := (Source and 4095) + 1;
      if (Target and 4095) + 1 < Count then
        Count := (Target and 4095) + 1;
    end
    else
    begin
      Count := 4096 - (Source and 4095);
      if 4096 - (Target and 4095) < Count then
        Count := 4096 - (Target and 4095);
    end;
    if UInt64(X[Rn]) < UInt64(Count) then
      Count := X[Rn];
    if IsBackward then
    begin
      CopyBytes(SourceAt - Count + 1, TargetAt - Count + 1, Integer(Count));
      X[Rs] := X[Rs] - Count;
      X[Rd] := X[Rd] - Count;
    end
    else
    begin
      CopyBytes(SourceAt, TargetAt, Integer(Count));
      X[Rs] := X[Rs] + Count;
      X[Rd] := X[Rd] + Count;
    end;
    X[Rn] := X[Rn] - Count;
  end;
end;

// SETP, SETM and SETE
procedure TMachine.FillMemory(W: Int64);
begin
  var Rd := Integer(W and 31);
  var Rn := Integer((W shr 5) and 31);
  var Value := X[Integer((W shr 16) and 31)] and 255;
  Value := Value or (Value shl 8);
  Value := Value or (Value shl 16);
  Value := Value or (Value shl 32);
  var Stage := (W shr 14) and 3;
  var IsUser := (W shr 12) and 1 <> 0;
  if (Stage = 3) or ((W shr 26) and 1 <> 0) then
    Undefined(W);
  if Stage = 0 then
    Flags := 2;
  if Stage <> 1 then
    Exit;
  while X[Rn] <> 0 do
  begin
    var Offset: Int64;
    if IsUser then
      FMemory.UserRights(True);
    try
      FMemory.Chunk(X[Rd], AccessWrite, Offset);
    finally
      if IsUser then
        FMemory.UserRights(False);
    end;
    var Count := 4096 - (X[Rd] and 4095);
    if UInt64(X[Rn]) < UInt64(Count) then
      Count := X[Rn];
    FillBytes(Offset, Integer(Count), Value);
    X[Rd] := X[Rd] + Count;
    X[Rn] := X[Rn] - Count;
  end;
end;

{ The snapshots }

const
  // The general and the vector registers, then the numbers of the CPU
  StateNumbers = 33 + 64 + 8;

function TMachine.SaveState: TArray<Int64>;
begin
  Result := nil;
  SetLength(Result, StateNumbers);
  for var I := 0 to 32 do
    Result[I] := X[I];
  for var I := 0 to 31 do
  begin
    Result[33 + I] := VLow[I];
    Result[65 + I] := VHigh[I];
  end;
  Result[97] := PC;
  Result[98] := Flags;
  Result[99] := Instructions;
  Result[100] := FLevel;
  Result[101] := Ord(FUsesOwnStack);
  Result[102] := FOtherStack;
  var Device := FDevices.SaveState;
  Result[103] := Length(Device);
  Result := Result + Device;
  // The system registers that are not 0
  var Count := 0;
  for var I := 0 to RegisterCount - 1 do
    if (FSys[I] <> 0) and not FIsFixed[I] then
    begin
      Result := Result + [I, FSys[I]];
      Inc(Count);
    end;
  Result[104] := Count;
end;

procedure TMachine.RestoreState(const S: TArray<Int64>);
begin
  for var I := 0 to 32 do
    X[I] := S[I];
  for var I := 0 to 31 do
  begin
    VLow[I] := S[33 + I];
    VHigh[I] := S[65 + I];
  end;
  PC := S[97];
  Flags := Integer(S[98]);
  Instructions := S[99];
  FLevel := Integer(S[100]);
  FUsesOwnStack := S[101] <> 0;
  FOtherStack := S[102];
  var At := StateNumbers;
  FDevices.Advance(Instructions);
  FDevices.RestoreState(Copy(S, At, Integer(S[103])));
  At := At + Integer(S[103]);
  // What is 0 is not in the list, and not all registers start as 0
  for var I := 0 to RegisterCount - 1 do
    if not FIsFixed[I] then
      FSys[I] := 0;
  for var I := 0 to Integer(S[104]) - 1 do
    FSys[Integer(S[At + I * 2])] := S[At + I * 2 + 1];
  FMemory.SetTables(FSys[SysTables0], FSys[SysTables1]);
  FollowControl;
  FMemory.SetLevel(FLevel);
  Reservation := -1;
  FWaiting := False;
  FState := TMachineState.Running;
end;

end.
