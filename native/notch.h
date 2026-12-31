// What the Objective-C files share, and everything the Blood half calls (`src/system/native.blood`).
// Everything runs on the main thread unless a comment says otherwise.
#import <AppKit/AppKit.h>

// Shared between the files here --------------------------------------------------------------------

/// Where the app listens. Set once by `notch_watch`.
extern NSString *notch_socket;
/// Sends the app one event. `src/app/inbox.blood` lists the kinds.
void notch_tell(NSString *kind, NSString *detail);
/// The notch's window, or nil before it opens.
NSWindow *notch_window(void);
void notch_look(bool again);
/// Has Spotify report its track (`notch spotify`).
void notch_read_spotify(void);
/// Starts the helper that reports what any app is playing, saving covers at `cover`.
void notch_listen(NSString *cover);

// Called from Blood --------------------------------------------------------------------------------

// window.m
void notch_prepare(void);
void notch_pace(uint32_t speed);
int32_t notch_over(void);

// events.m
void notch_watch(const char *socket_path, const char *self_path);

// media.m
void notch_media(uint32_t command);
void notch_mode(uint32_t command, uint32_t mode);
void notch_seek(uint64_t ms);

// connect.m
int32_t notch_connect(uint32_t act);
int32_t notch_login(uint32_t act);

// colour.m
int32_t notch_colour(uint32_t act);

// lights.m
void notch_lights(const float *v, size_t n);

// calendar.m
void notch_day(uint32_t ask);
void notch_join(const char *link);
void notch_page(const char *link);
void notch_mail(const char *to, const char *about);

// shelf.m
void notch_drag(const char *entry);
void notch_file(const char *entry, uint32_t show);
void notch_tidy(const char *shelf);
void notch_take_drops(uint32_t on);

// usage.m
void notch_usage(const char *log);

// session.m
void notch_copy(const char *text);
int32_t notch_end(int32_t pid, const char *tty);
int32_t notch_terminal(uint8_t *out, size_t n);
