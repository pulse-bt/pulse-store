#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/// A buffer owned by the caller; release it with ps_free.
typedef struct { uint8_t *bytes; size_t length; } PSData;
void ps_free(PSData *data);

/// Text of the last error on this thread.
const char *ps_last_error(void);

/// Opens a .p12. Key and certificate come back as DER, the chain as PEM.
/// 0 = ok, 1 = wrong password or an old cipher, 2 = not a .p12
int ps_open_p12(const uint8_t *p12, size_t length, const char *password, PSData *key, PSData *cert, PSData *chain);

/// 0 = ok. notAfter is in unix time.
int ps_cert_info(PSData cert, PSData *name, int64_t *notAfter);
int ps_key_matches(PSData key, PSData cert);

/// The plist inside a .mobileprovision. 0 = ok
int ps_profile_plist(const uint8_t *profile, size_t length, PSData *plist);

/// Request for Apple's revocation service. 0 = ok
int ps_ocsp_request(PSData cert, PSData chain, PSData *request, PSData *url);
/// 0 = valid, 1 = revoked, -1 = no trustworthy answer
int ps_ocsp_result(PSData cert, PSData chain, const uint8_t *response, size_t length);

/// 1 = protected by the App Store, 0 = not, -1 = not an iOS program
int ps_is_encrypted(const char *executable);

int ps_unpack(const char *ipa, const char *folder);
/// Signs the unpacked app in `folder` and packs it into `output`. 0 = ok
int ps_sign(const char *folder, PSData key, PSData cert, PSData chain, const char *profile,
            const char *entitlements, const char *bundleId, const char *output);

#ifdef __cplusplus
}
#endif
