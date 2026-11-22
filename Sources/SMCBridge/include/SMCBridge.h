#ifndef SMCBRIDGE_H
#define SMCBRIDGE_H

#include <IOKit/IOKitLib.h>
#include <stdbool.h>

/// Opens a connection to the AppleSMC service. Returns 0 on failure.
io_connect_t smc_open(void);
void smc_close(io_connect_t conn);

/// Reads a 4-character SMC key and converts it to a double.
/// Supports flt, sp78, fpe2, ui8, ui16, ui32, si16. Returns false if the key is missing or unsupported.
bool smc_read_double(io_connect_t conn, const char key[4], double *out);

#endif
