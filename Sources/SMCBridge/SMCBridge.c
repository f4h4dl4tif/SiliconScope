#include "SMCBridge.h"
#include <string.h>

// Layout of the AppleSMC user-client structure (selector 2). Must stay 80 bytes.
typedef struct {
    unsigned char major, minor, build, reserved;
    unsigned short release;
} SMCVersion;

typedef struct {
    unsigned short version, length;
    unsigned int cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimitData;

typedef struct {
    unsigned int dataSize;
    unsigned int dataType;
    unsigned char dataAttributes;
} SMCKeyInfo;

typedef struct {
    unsigned int key;
    SMCVersion vers;
    SMCPLimitData pLimitData;
    SMCKeyInfo keyInfo;
    unsigned char result, status, data8;
    unsigned int data32;
    unsigned char bytes[32];
} SMCKeyData;

_Static_assert(sizeof(SMCKeyData) == 80, "SMCKeyData layout");

enum { kSMCUserClient = 2, kSMCReadBytes = 5, kSMCReadKeyInfo = 9 };

static unsigned int fourcc(const char k[4]) {
    return ((unsigned int)k[0] << 24) | ((unsigned int)k[1] << 16) | ((unsigned int)k[2] << 8) | (unsigned int)k[3];
}

io_connect_t smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    return kr == KERN_SUCCESS ? conn : 0;
}

void smc_close(io_connect_t conn) {
    if (conn) IOServiceClose(conn);
}

static bool smc_call(io_connect_t conn, SMCKeyData *in, SMCKeyData *out) {
    size_t outSize = sizeof(SMCKeyData);
    return IOConnectCallStructMethod(conn, kSMCUserClient, in, sizeof(SMCKeyData), out, &outSize) == KERN_SUCCESS
        && out->result == 0;
}

bool smc_read_double(io_connect_t conn, const char key[4], double *out) {
    if (!conn) return false;
    SMCKeyData in, info, val;
    memset(&in, 0, sizeof in); memset(&info, 0, sizeof info); memset(&val, 0, sizeof val);

    in.key = fourcc(key);
    in.data8 = kSMCReadKeyInfo;
    if (!smc_call(conn, &in, &info)) return false;

    in.keyInfo.dataSize = info.keyInfo.dataSize;
    in.data8 = kSMCReadBytes;
    if (!smc_call(conn, &in, &val)) return false;

    unsigned int type = info.keyInfo.dataType;
    unsigned int size = info.keyInfo.dataSize;
    const unsigned char *b = val.bytes;

    if (type == fourcc("flt ") && size == 4) {
        float f; memcpy(&f, b, 4); *out = f; return true;              // little-endian on Apple Silicon
    }
    if (type == fourcc("sp78") && size == 2) {
        *out = (short)((b[0] << 8) | b[1]) / 256.0; return true;
    }
    if (type == fourcc("fpe2") && size == 2) {
        *out = ((b[0] << 8) | b[1]) / 4.0; return true;
    }
    if (type == fourcc("ui8 ") && size == 1) { *out = b[0]; return true; }
    if (type == fourcc("ui16") && size == 2) { *out = (b[0] << 8) | b[1]; return true; }
    if (type == fourcc("ui32") && size == 4) {
        *out = ((unsigned int)b[0] << 24) | ((unsigned int)b[1] << 16) | ((unsigned int)b[2] << 8) | b[3]; return true;
    }
    if (type == fourcc("si16") && size == 2) { *out = (short)((b[0] << 8) | b[1]); return true; }
    return false;
}
