// LogicBridge: CarbonCore collation (UCCreateCollator & co.) on ICU's C API, which libicucore exports
// (Darling's original uses icu::Collator, a C++ API that Apple's and our libicucore do not export).
#include <CoreServices/CoreServices.h>
#include <CarbonCore/UnicodeUtilities.h>
#include <unicode/ucol.h>
#include <stdlib.h>
#include <string.h>

static UColAttributeValue lb_strength(uint32_t options)
{
	UColAttributeValue strength = UCOL_DEFAULT_STRENGTH;
	if (options & kUCCollateComposeInsensitiveMask) strength = UCOL_QUATERNARY;
	if (options & kUCCollateCaseInsensitiveMask) strength = UCOL_SECONDARY;
	if (options & kUCCollateDiacritInsensitiveMask) strength = UCOL_PRIMARY;
	return strength;
}

static UCollator* lb_open(const char* locale, uint32_t options)
{
	UErrorCode code = U_ZERO_ERROR;
	UCollator* c = ucol_open(locale, &code);
	if (U_FAILURE(code) || !c) return NULL;
	code = U_ZERO_ERROR;
	ucol_setAttribute(c, UCOL_STRENGTH, lb_strength(options), &code);
	if (options & kUCCollateDigitsAsNumberMask) { code = U_ZERO_ERROR; ucol_setAttribute(c, UCOL_NUMERIC_COLLATION, UCOL_ON, &code); }
	return c;
}

static void lb_result(UCollationResult r, Boolean* equiv, int32_t* order)
{
	if (equiv) *equiv = r == UCOL_EQUAL;
	if (order) *order = r == UCOL_GREATER ? 1 : (r == UCOL_LESS ? -1 : 0);
}

OSStatus UCCreateCollator(LocaleRef locale, LocaleOperationVariant opVariant, uint32_t options, CollatorRef* collator)
{
	if (!collator) return paramErr;
	UCollator* c = lb_open("", options); /* LocaleRef 0 = current locale; ICU "" = default locale */
	*collator = (CollatorRef)c;
	return c ? noErr : paramErr;
}

OSStatus UCGetCollationKey(CollatorRef collator, const UniChar* text, unsigned long textlen, unsigned long maxKeySize, unsigned long* actualKeySize, uint32_t* collationKey)
{
	if (!text || !actualKeySize || !collationKey || !collator) return paramErr;
	int32_t need = ucol_getSortKey((const UCollator*)collator, (const UChar*)text, (int32_t)textlen, NULL, 0);
	*actualKeySize = 0;
	if (need <= 0) return paramErr;
	if ((size_t)need > sizeof(uint32_t) * maxKeySize) return kUCOutputBufferTooSmall;
	memset(collationKey, 0, sizeof(uint32_t) * maxKeySize);
	ucol_getSortKey((const UCollator*)collator, (const UChar*)text, (int32_t)textlen, (uint8_t*)collationKey, need);
	*actualKeySize = (need + sizeof(uint32_t) - 1) / sizeof(uint32_t);
	return noErr;
}

OSStatus UCCompareCollationKeys(const uint32_t* key1, unsigned long key1len, const uint32_t* key2, unsigned long key2len, Boolean* equiv, int32_t* order)
{
	if (!equiv && !order) return paramErr;
	size_t a = key1len * sizeof(uint32_t), b = key2len * sizeof(uint32_t);
	int c = memcmp(key1, key2, a < b ? a : b);
	if (c == 0) c = a < b ? -1 : (a > b ? 1 : 0);
	lb_result(c < 0 ? UCOL_LESS : (c > 0 ? UCOL_GREATER : UCOL_EQUAL), equiv, (int32_t*)order);
	return noErr;
}

OSStatus UCCompareText(CollatorRef collator, const UniChar* text1, unsigned long text1len, const UniChar* text2, unsigned long text2len, Boolean* equiv, int32_t* order)
{
	if (!equiv && !order) return paramErr;
	if (!text1 || !text2 || !collator) return paramErr;
	lb_result(ucol_strcoll((const UCollator*)collator, (const UChar*)text1, (int32_t)text1len, (const UChar*)text2, (int32_t)text2len), equiv, (int32_t*)order);
	return noErr;
}

OSStatus UCDisposeCollator(CollatorRef* collator)
{
	if (!collator) return paramErr;
	if (*collator) ucol_close((UCollator*)*collator);
	*collator = NULL;
	return noErr;
}

static OSStatus lb_compare_once(const char* locale, uint32_t options, const UniChar* t1, unsigned long l1, const UniChar* t2, unsigned long l2, Boolean* equiv, int32_t* order)
{
	UCollator* c = lb_open(locale, options);
	if (!c) return paramErr;
	OSStatus rv = UCCompareText((CollatorRef)c, t1, l1, t2, l2, equiv, order);
	ucol_close(c);
	return rv;
}

OSStatus UCCompareTextDefault(uint32_t options, const UniChar* t1, unsigned long l1, const UniChar* t2, unsigned long l2, Boolean* equiv, int32_t* order)
{ return lb_compare_once("", options, t1, l1, t2, l2, equiv, order); }

OSStatus UCCompareTextNoLocale(uint32_t options, const UniChar* t1, unsigned long l1, const UniChar* t2, unsigned long l2, Boolean* equiv, int32_t* order)
{ return lb_compare_once("root", options, t1, l1, t2, l2, equiv, order); }
