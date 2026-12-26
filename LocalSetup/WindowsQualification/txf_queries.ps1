# Source-only module: importing this file does not open a file, load C#, or run a VM.
# Invoke only from the owned-fixture runner AFTER its independent topology/nonce checks.
# Public SDK: microsoft/win32metadata main/generation/WinSDK/RecompiledIdlHeaders/um/winioctl.h
# Reviewed downloaded SHA256: fd284d5dc0751d86aefb465646ce7700370f77973e741a220d3f3b7a55d5f292
# FSCTL_TXFS_QUERY_RM_INFORMATION = CTL_CODE(9,82,0,1) = 0x94148
# FSCTL_TXFS_GET_METADATA_INFO    = CTL_CODE(9,91,0,1) = 0x9416c
# No start/shutdown/reset/modify/repair FSCTL exists in this module.
# Definitions and documented field meanings are preserved; no clean-state admission is inferred.

function Invoke-TernDriveTxFReadOnlyQueries {
    [CmdletBinding()]
    param()
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'The TxF observation module requires the owned Windows guest.'
    }
    if (-not ('TernDriveTxFReadOnlyV1.Queries' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace TernDriveTxFReadOnlyV1 {
    [StructLayout(LayoutKind.Sequential, Pack=8)]
    public struct QueryRMInformation {
        public UInt32 BytesRequired;
        public UInt64 TailLsn, CurrentLsn, ArchiveTailLsn, LogContainerSize;
        public Int64 HighestVirtualClock;
        public UInt32 LogContainerCount, LogContainerCountMax, LogContainerCountMin;
        public UInt32 LogGrowthIncrement, LogAutoShrinkPercentage, Flags;
        public UInt16 LoggingMode, Reserved;
        public UInt32 RmState;
        public UInt64 LogCapacity, LogFree, TopsSize, TopsUsed, TransactionCount;
        public UInt64 OnePCCount, TwoPCCount, NumberLogFileFull, OldestTransactionAge;
        public Guid RMName;
        public UInt32 TmLogPathOffset;
    }

    [StructLayout(LayoutKind.Sequential, Pack=8)]
    public struct MetadataInformation {
        public Int64 TxfFileIdLow, TxfFileIdHigh;
        public Guid LockingTransaction;
        public UInt64 LastLsn;
        public UInt32 TransactionState;
    }

    public sealed class Attempt {
        public UInt32 RequestedBytes, ReturnedBytes;
        public bool Success;
        public Int32 Win32Error;
        // The entire zero-initialized bounded output is retained, including the
        // first BytesRequired field when an error returns zero ReturnedBytes.
        public string RawBufferBase64;
    }

    public sealed class Observation {
        public string Path, Operation;
        public UInt32 ControlCode;
        public bool HandleOpened;
        public Int32 OpenWin32Error;
        public Attempt[] Attempts;
        public Dictionary<string, object> Fields;
        public string ParseFailure;
    }

    public sealed class Result {
        public Int32 SchemaVersion = 1;
        public string SDKHeaderSHA256 = "fd284d5dc0751d86aefb465646ce7700370f77973e741a220d3f3b7a55d5f292";
        public string ObservedAtUTC;
        public Int32 QueryRMStructureBytes, MetadataStructureBytes;
        public bool MutationRequested = false, WritableAdmission = false;
        public Observation[] Observations;
    }

    public static class Queries {
        private const UInt32 GenericRead = 0x80000000;
        private const UInt32 ReadWriteDeleteSharing = 7, OpenExisting = 3, BackupSemantics = 0x02000000;
        private const UInt32 QueryRM = 0x94148, GetMetadata = 0x9416c;
        private const Int32 MaximumOutput = 65536;

        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
        private static extern SafeFileHandle CreateFileW(string name, UInt32 access, UInt32 sharing,
            IntPtr security, UInt32 disposition, UInt32 flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError=true, ExactSpelling=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool DeviceIoControl(SafeFileHandle handle, UInt32 control,
            IntPtr input, UInt32 inputBytes, [Out] byte[] output, UInt32 outputBytes,
            out UInt32 returnedBytes, IntPtr overlapped);

        private static T Parse<T>(byte[] buffer) where T : struct {
            GCHandle pin = GCHandle.Alloc(buffer, GCHandleType.Pinned);
            try { return (T)Marshal.PtrToStructure(pin.AddrOfPinnedObject(), typeof(T)); }
            finally { pin.Free(); }
        }

        private static Dictionary<string, object> MetadataFields(MetadataInformation value) {
            return new Dictionary<string, object> {
                {"TxfFileIdLow", value.TxfFileIdLow}, {"TxfFileIdHigh", value.TxfFileIdHigh},
                {"LockingTransaction", value.LockingTransaction.ToString("D")},
                {"LastLsn", value.LastLsn}, {"TransactionState", value.TransactionState}
            };
        }

        private static Dictionary<string, object> RMFields(QueryRMInformation value, byte[] buffer, UInt32 returned) {
            Dictionary<string, object> fields = new Dictionary<string, object> {
                {"BytesRequired", value.BytesRequired}, {"TailLsn", value.TailLsn},
                {"CurrentLsn", value.CurrentLsn}, {"ArchiveTailLsn", value.ArchiveTailLsn},
                {"LogContainerSize", value.LogContainerSize}, {"HighestVirtualClock", value.HighestVirtualClock},
                {"LogContainerCount", value.LogContainerCount}, {"LogContainerCountMax", value.LogContainerCountMax},
                {"LogContainerCountMin", value.LogContainerCountMin}, {"LogGrowthIncrement", value.LogGrowthIncrement},
                {"LogAutoShrinkPercentage", value.LogAutoShrinkPercentage}, {"Flags", value.Flags},
                {"LoggingMode", value.LoggingMode}, {"Reserved", value.Reserved}, {"RmState", value.RmState},
                {"LogCapacity", value.LogCapacity}, {"LogFree", value.LogFree}, {"TopsSize", value.TopsSize},
                {"TopsUsed", value.TopsUsed}, {"TransactionCount", value.TransactionCount},
                {"OnePCCount", value.OnePCCount}, {"TwoPCCount", value.TwoPCCount},
                {"NumberLogFileFull", value.NumberLogFileFull}, {"OldestTransactionAge", value.OldestTransactionAge},
                {"RMName", value.RMName.ToString("D")}, {"TmLogPathOffset", value.TmLogPathOffset}
            };
            if (value.TmLogPathOffset != 0) {
                UInt32 offset = value.TmLogPathOffset;
                if (offset < 176 || (offset & 1) != 0 || offset >= returned || returned > buffer.Length)
                    throw new FormatException("TM log path offset is outside returned bytes");
                Int32 end = (Int32)offset;
                while (end + 1 < returned && (buffer[end] != 0 || buffer[end+1] != 0)) end += 2;
                if (end + 1 >= returned) throw new FormatException("TM log path is not terminated");
                // This is an observed string only. Never open or execute it.
                fields.Add("TmLogPath", new UnicodeEncoding(false, false, true).GetString(buffer, (Int32)offset, end-(Int32)offset));
            }
            return fields;
        }

        private static Observation Query(string path, UInt32 control) {
            Observation result = new Observation {
                Path=path, ControlCode=control,
                Operation=control == QueryRM ? "FSCTL_TXFS_QUERY_RM_INFORMATION" : "FSCTL_TXFS_GET_METADATA_INFO",
                Attempts=new Attempt[0]
            };
            using (SafeFileHandle handle = CreateFileW(path, GenericRead, ReadWriteDeleteSharing,
                IntPtr.Zero, OpenExisting, BackupSemantics, IntPtr.Zero)) {
                Int32 openError = Marshal.GetLastWin32Error();
                if (handle.IsInvalid) { result.OpenWin32Error=openError; return result; }
                result.HandleOpened=true;
                List<Attempt> attempts = new List<Attempt>();
                Int32 size = control == QueryRM ? 4096 : 48;
                for (Int32 trial=0; trial<2; trial++) {
                    byte[] buffer = new byte[size]; UInt32 returned;
                    bool success = DeviceIoControl(handle, control, IntPtr.Zero, 0, buffer,
                        (UInt32)buffer.Length, out returned, IntPtr.Zero);
                    Int32 error = success ? 0 : Marshal.GetLastWin32Error();
                    attempts.Add(new Attempt { RequestedBytes=(UInt32)size, ReturnedBytes=returned,
                        Success=success, Win32Error=error, RawBufferBase64=Convert.ToBase64String(buffer) });
                    result.Attempts=attempts.ToArray();
                    if (success) {
                        try {
                            Int32 minimum = control == QueryRM ? 176 : 48;
                            if (returned < minimum || returned > buffer.Length)
                                throw new FormatException("Returned byte count does not contain the SDK structure");
                            result.Fields = control == QueryRM ? RMFields(Parse<QueryRMInformation>(buffer), buffer, returned)
                                                             : MetadataFields(Parse<MetadataInformation>(buffer));
                        } catch (Exception exception) { result.ParseFailure=exception.Message; }
                        break;
                    }
                    // ERROR_RM_NOT_ACTIVE and every other error are observations;
                    // never start/reset an RM to make a query succeed.
                    if (control != QueryRM || trial != 0 || (error != 122 && error != 234)) break;
                    UInt32 needed = BitConverter.ToUInt32(buffer, 0);
                    if (needed <= size || needed > MaximumOutput) break;
                    size=(Int32)needed;
                }
            }
            return result;
        }

        public static Result Run() {
            Int32 rmBytes=Marshal.SizeOf(typeof(QueryRMInformation));
            Int32 metadataBytes=Marshal.SizeOf(typeof(MetadataInformation));
            if (rmBytes != 176 || metadataBytes != 48 ||
                Marshal.OffsetOf(typeof(QueryRMInformation), "RmState").ToInt32() != 76 ||
                Marshal.OffsetOf(typeof(QueryRMInformation), "TransactionCount").ToInt32() != 112 ||
                Marshal.OffsetOf(typeof(MetadataInformation), "TransactionState").ToInt32() != 40)
                throw new InvalidOperationException("Unexpected public SDK structure layout");
            return new Result {
                ObservedAtUTC=DateTime.UtcNow.ToString("o"), QueryRMStructureBytes=rmBytes,
                MetadataStructureBytes=metadataBytes, Observations=new Observation[] {
                    Query(@"T:\", QueryRM), Query(@"\\.\T:", QueryRM),
                    Query(@"T:\", GetMetadata), Query(@"T:\WindowsOrigin\payload.bin", GetMetadata)
                }
            };
        }
    }
}
'@
    }
    [TernDriveTxFReadOnlyV1.Queries]::Run()
}
