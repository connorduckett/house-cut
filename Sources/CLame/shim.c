#include "lame.h"
// libmp3lame.a can also decode, through mpg123. House Cut only encodes, so these are never reached.
int mpg123_decode_frame(void) { return -1; }
int mpg123_decoder(void) { return -1; }
int mpg123_delete(void) { return -1; }
int mpg123_feed(void) { return -1; }
int mpg123_format2(void) { return -1; }
int mpg123_format_none(void) { return -1; }
int mpg123_getformat(void) { return -1; }
int mpg123_getstate2(void) { return -1; }
int mpg123_info2(void) { return -1; }
int mpg123_init(void) { return -1; }
int mpg123_new(void) { return -1; }
int mpg123_open_feed(void) { return -1; }
int mpg123_param2(void) { return -1; }
int mpg123_set_moreinfo(void) { return -1; }
int mpg123_spf(void) { return -1; }
