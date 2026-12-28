#include "Signer.h"
#include "common.h"
#include "bundle.h"
#include "openssl.h"
#include "archive.h"

#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/ocsp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/rand.h>
#include <openssl/x509v3.h>

// MARK: zsign's log, kept in memory instead of being printed

static thread_local string lastError;
int ZLog::g_nLogLevel = ZLog::E_ERROR;
void ZLog::_Print(const char* text, int) { lastError = text; }
void ZLog::Print(const char*) {}
void ZLog::PrintV(const char*, ...) {}
void ZLog::Print(int, const char*) {}
void ZLog::PrintV(int, const char*, ...) {}
void ZLog::Debug(const char*) {}
void ZLog::DebugV(const char*, ...) {}
bool ZLog::Warn(const char*) { return false; }
bool ZLog::WarnV(const char*, ...) { return false; }
bool ZLog::Success(const char*) { return true; }
bool ZLog::SuccessV(const char*, ...) { return true; }
bool ZLog::Error(const char* text) { _Print(text); return false; }
bool ZLog::ErrorV(const char* szFormat, ...) { FORMAT_V(szFormat, text); _Print(text); return false; }
bool ZLog::PrintResult(bool ok, const char* text) { return ok ? true : Error(text); }
bool ZLog::PrintResultV(bool ok, const char* szFormat, ...) { FORMAT_V(szFormat, text); return ok ? true : Error(text); }

// MARK: helpers

template <typename T, void (*F)(T*)> struct Freer { void operator()(T* p) const { F(p); } };
typedef unique_ptr<X509, Freer<X509, X509_free>> Cert;
typedef unique_ptr<EVP_PKEY, Freer<EVP_PKEY, EVP_PKEY_free>> Key;
static void freeStack(STACK_OF(X509)* s) { sk_X509_pop_free(s, X509_free); }
typedef unique_ptr<STACK_OF(X509), Freer<STACK_OF(X509), freeStack>> Chain;
static void freeBio(BIO* b) { BIO_free_all(b); }
typedef unique_ptr<BIO, Freer<BIO, freeBio>> Bio;

static PSData copyOut(const void* bytes, size_t length)
{
	PSData d = { (uint8_t*)malloc(length + 1), length };
	memcpy(d.bytes, bytes, length);
	d.bytes[length] = 0;
	return d;
}
static PSData copyOut(BIO* bio)
{
	char* p = NULL;
	long n = BIO_get_mem_data(bio, &p);
	return copyOut(p, n > 0 ? (size_t)n : 0);
}
static Cert readCert(PSData d)
{
	const uint8_t* p = d.bytes;
	return Cert(d2i_X509(NULL, &p, (long)d.length));
}
static Key readKey(PSData d)
{
	const uint8_t* p = d.bytes;
	return Key(d2i_AutoPrivateKey(NULL, &p, (long)d.length));
}
static Chain readChain(PSData d)
{
	Chain chain(sk_X509_new_null());
	if (d.length) {
		Bio in(BIO_new_mem_buf(d.bytes, (int)d.length));
		while (X509* c = PEM_read_bio_X509(in.get(), NULL, NULL, NULL)) sk_X509_push(chain.get(), c);
		ERR_clear_error();
	}
	return chain;
}
static Cert findIssuer(X509* cert, STACK_OF(X509)* chain)
{
	for (int i = 0; i < sk_X509_num(chain); i++) {
		X509* c = sk_X509_value(chain, i);
		if (X509_check_issued(c, cert) == X509_V_OK) { X509_up_ref(c); return Cert(c); }
	}
	const char* pem = ZSignAsset::WWDRIntermediatePEM(X509_issuer_name_hash(cert));
	if (!pem) return Cert();
	Bio in(BIO_new_mem_buf(pem, -1));
	return Cert(PEM_read_bio_X509(in.get(), NULL, NULL, NULL));
}

extern "C" {

void ps_free(PSData* d)
{
	if (d->bytes) { OPENSSL_cleanse(d->bytes, d->length); free(d->bytes); }
	d->bytes = NULL; d->length = 0;
}
const char* ps_last_error(void) { return lastError.c_str(); }

// MARK: certificates

int ps_open_p12(const uint8_t* bytes, size_t length, const char* password, PSData* key, PSData* cert, PSData* chain)
{
	const uint8_t* p = bytes;
	unique_ptr<PKCS12, Freer<PKCS12, PKCS12_free>> p12(d2i_PKCS12(NULL, &p, (long)length));
	if (!p12) { ERR_clear_error(); return 2; }
	EVP_PKEY* k = NULL; X509* c = NULL; STACK_OF(X509)* ca = NULL;
	int ok = PKCS12_parse(p12.get(), password, &k, &c, &ca);
	Key keyRef(k); Cert certRef(c); Chain chainRef(ca);
	ERR_clear_error();
	if (!ok || !k || !c) return 1;

	Bio kb(BIO_new(BIO_s_mem())), cb(BIO_new(BIO_s_mem())), ab(BIO_new(BIO_s_mem()));
	i2d_PrivateKey_bio(kb.get(), k);
	i2d_X509_bio(cb.get(), c);
	for (int i = 0; ca && i < sk_X509_num(ca); i++) PEM_write_bio_X509(ab.get(), sk_X509_value(ca, i));
	*key = copyOut(kb.get()); *cert = copyOut(cb.get()); *chain = copyOut(ab.get());
	return 0;
}

int ps_cert_info(PSData data, PSData* name, int64_t* notAfter)
{
	Cert cert = readCert(data);
	if (!cert) return 1;
	unsigned char* text = NULL;
	int n = -1, i = X509_NAME_get_index_by_NID(X509_get_subject_name(cert.get()), NID_commonName, -1);
	if (i >= 0) n = ASN1_STRING_to_UTF8(&text, X509_NAME_ENTRY_get_data(X509_NAME_get_entry(X509_get_subject_name(cert.get()), i)));
	*name = copyOut(n > 0 ? (const void*)text : "", n > 0 ? (size_t)n : 0);
	OPENSSL_free(text);
	int days = 0, seconds = 0;
	if (!ASN1_TIME_diff(&days, &seconds, NULL, X509_get0_notAfter(cert.get()))) return 1;
	*notAfter = (int64_t)time(NULL) + (int64_t)days * 86400 + seconds;
	return 0;
}

int ps_key_matches(PSData key, PSData cert)
{
	Key k = readKey(key); Cert c = readCert(cert);
	int ok = k && c && X509_check_private_key(c.get(), k.get()) == 1;
	ERR_clear_error();
	return ok;
}

int ps_profile_plist(const uint8_t* profile, size_t length, PSData* plist)
{
	string out;
	bool ok = ZSignAsset::GetCMSContent(string((const char*)profile, length), out) && !out.empty();
	ERR_clear_error();
	if (!ok) return 1;
	*plist = copyOut(out.data(), out.size());
	return 0;
}

// MARK: revocation

int ps_ocsp_request(PSData certData, PSData chainData, PSData* request, PSData* url)
{
	Cert cert = readCert(certData);
	Chain chain = readChain(chainData);
	Cert issuer = cert ? findIssuer(cert.get(), chain.get()) : Cert();
	if (!issuer) return 1;
	STACK_OF(OPENSSL_STRING)* urls = X509_get1_ocsp(cert.get());
	if (!urls || sk_OPENSSL_STRING_num(urls) < 1) return 1;
	const char* first = sk_OPENSSL_STRING_value(urls, 0);
	*url = copyOut(first, strlen(first));
	X509_email_free(urls);

	OCSP_REQUEST* req = OCSP_REQUEST_new();
	OCSP_request_add0_id(req, OCSP_cert_to_id(EVP_sha1(), cert.get(), issuer.get()));
	unsigned char* der = NULL;
	int n = i2d_OCSP_REQUEST(req, &der);
	OCSP_REQUEST_free(req);
	if (n <= 0) { ps_free(url); return 1; }
	*request = copyOut(der, (size_t)n);
	OPENSSL_free(der);
	return 0;
}

int ps_ocsp_result(PSData certData, PSData chainData, const uint8_t* bytes, size_t length)
{
	Cert cert = readCert(certData);
	Chain chain = readChain(chainData);
	Cert issuer = cert ? findIssuer(cert.get(), chain.get()) : Cert();
	if (!issuer) return -1;
	const uint8_t* p = bytes;
	unique_ptr<OCSP_RESPONSE, Freer<OCSP_RESPONSE, OCSP_RESPONSE_free>> response(d2i_OCSP_RESPONSE(NULL, &p, (long)length));
	if (!response || OCSP_response_status(response.get()) != OCSP_RESPONSE_STATUS_SUCCESSFUL) { ERR_clear_error(); return -1; }
	unique_ptr<OCSP_BASICRESP, Freer<OCSP_BASICRESP, OCSP_BASICRESP_free>> basic(OCSP_response_get1_basic(response.get()));
	if (!basic) return -1;

	// The answer travels over plain HTTP, so it counts only when signed by the certificate's issuer
	unique_ptr<X509_STORE, Freer<X509_STORE, X509_STORE_free>> store(X509_STORE_new());
	X509_STORE_add_cert(store.get(), issuer.get());
	X509_STORE_set_flags(store.get(), X509_V_FLAG_PARTIAL_CHAIN);
	Chain helpers(sk_X509_new_null());
	X509_up_ref(issuer.get());
	sk_X509_push(helpers.get(), issuer.get());
	bool trusted = OCSP_basic_verify(basic.get(), helpers.get(), store.get(), 0) == 1;

	int status = -1, reason = 0;
	ASN1_GENERALIZEDTIME *revoked = NULL, *thisUpdate = NULL, *nextUpdate = NULL;
	OCSP_CERTID* id = OCSP_cert_to_id(EVP_sha1(), cert.get(), issuer.get());
	bool found = OCSP_resp_find_status(basic.get(), id, &status, &reason, &revoked, &thisUpdate, &nextUpdate) == 1;
	OCSP_CERTID_free(id);
	bool fresh = found && OCSP_check_validity(thisUpdate, nextUpdate, 86400, -1) == 1;
	ERR_clear_error();
	if (!trusted || !fresh) return -1;
	return status == V_OCSP_CERTSTATUS_GOOD ? 0 : status == V_OCSP_CERTSTATUS_REVOKED ? 1 : -1;
}

// MARK: apps

static uint32_t swap32(uint32_t v) { return __builtin_bswap32(v); }

int ps_is_encrypted(const char* path)
{
	string d;
	if (!ZFile::ReadFile(path, d) || d.size() < 32) return -1;
	auto u32 = [&](size_t at) { uint32_t v = 0; if (at <= d.size() - 4) memcpy(&v, d.data() + at, 4); return v; };
	auto slice = [&](size_t base) -> int {
		if (base > d.size() - 32) return -1;
		uint32_t magic = u32(base);
		if (magic != 0xfeedfacf && magic != 0xfeedface) return -1;
		size_t at = base + (magic == 0xfeedfacf ? 32 : 28);
		for (uint32_t i = 0, n = u32(base + 16); i < n && at <= d.size() - 20; i++) {
			uint32_t cmd = u32(at), size = u32(at + 4);
			if ((cmd == 0x21 || cmd == 0x2c) && u32(at + 16) != 0) return 1;
			if (size < 8) return -1;
			at += size;
		}
		return 0;
	};
	if (u32(0) != 0xbebafeca) return slice(0);
	int result = -1;
	for (uint32_t i = 0, n = min(swap32(u32(4)), (uint32_t)16); i < n; i++) {
		int r = slice(swap32(u32(8 + i * 20 + 8)));
		if (r == 1) return 1;
		if (r == 0) result = 0;
	}
	return result;
}

int ps_unpack(const char* ipa, const char* folder)
{
	lastError.clear();
	return Zip::Extract(ipa, folder) ? 0 : 1;
}

int ps_sign(const char* folder, PSData keyData, PSData certData, PSData chainData, const char* profile,
            const char* entitlements, const char* bundleId, const char* output)
{
	lastError.clear();
	Key key = readKey(keyData); Cert cert = readCert(certData); Chain chain = readChain(chainData);
	if (!key || !cert) { lastError = "certificate"; return 1; }

	// zsign reads the key from a file, so it gets a temporary one behind a random password
	unsigned char noise[24]; char password[49];
	if (RAND_bytes(noise, sizeof(noise)) != 1) { lastError = "random"; return 1; }
	for (int i = 0; i < 24; i++) snprintf(password + i * 2, 3, "%02x", noise[i]);
	string keyFile = string(output) + ".key";
	bool written = false;
	{
		unique_ptr<PKCS12, Freer<PKCS12, PKCS12_free>> p12(PKCS12_create(password, "store", key.get(), cert.get(), chain.get(), 0, 0, 0, 0, 0));
		Bio out(BIO_new(BIO_s_mem()));
		if (p12 && i2d_PKCS12_bio(out.get(), p12.get())) {
			PSData d = copyOut(out.get());
			written = ZFile::WriteFile(keyFile.c_str(), (const char*)d.bytes, d.length);
			ps_free(&d);
		}
	}
	ZSignAsset asset;
	bool ok = written && asset.Init("", keyFile, profile, entitlements, password, false, true, false);
	ZFile::RemoveFile(keyFile.c_str());
	OPENSSL_cleanse(password, sizeof(password));
	if (!ok) return 1;

	// One profile covers one app, so nested apps that need their own are left out
	ZBundle bundle;
	bundle.m_bEnableDocuments = false;
	bundle.m_bInjectExtensions = false;
	bundle.m_bRemoveExtensions = true;
	bundle.m_bRemoveWatchApp = true;
	bundle.m_bRemoveUISupportedDevices = true;
	if (!bundle.SignFolder(&asset, folder, bundleId, "", "", vector<string>(), vector<string>(), true, false, false)) return 2;
	ZFile::RemoveFile(output);
	return Zip::Archive(folder, output, 1) ? 0 : 3;
}

}
