#ifndef JSTI_LINUX_SUPPORT_INTERNAL_H
#define JSTI_LINUX_SUPPORT_INTERNAL_H

#include "include/CLinuxSupport.h"
#include <glib.h>

/* Writes a formatted, always-terminated message into a caller buffer. */
void jsti_set_error(char *error, size_t capacity, const char *format, ...) G_GNUC_PRINTF(3, 4);
int32_t jsti_x11_modifier_self_test(char *error, size_t capacity);
int32_t jsti_x11_action_shortcuts_self_test(char *error, size_t capacity);
int32_t jsti_portal_self_test(char *error, size_t capacity);

/* Runs `work(data)` on the default (GTK) main context and waits for it, at
 * most `timeout_ms`. Runs inline on the owning thread. Returns FALSE on
 * timeout or when no main loop is running; the work is then abandoned and
 * must not touch caller memory, so callers pass heap state it owns. */
typedef struct JSTIMainCall JSTIMainCall;
typedef void (*jsti_main_work_fn)(JSTIMainCall *call, gpointer data);
gboolean jsti_main_invoke_sync(jsti_main_work_fn work, gpointer data, GDestroyNotify destroy, guint timeout_ms);
/* Called by asynchronous main-thread work to release the waiting caller. */
void jsti_main_call_complete(JSTIMainCall *call);

/* TRUE while the GTK window's main loop is running. */
gboolean jsti_window_loop_running(void);
struct _GtkWindow;
void jsti_setup_open(struct _GtkWindow *owner);
void jsti_setup_close(void);
int32_t jsti_setup_self_test(struct _GtkWindow *owner, char *error, size_t capacity);

/* For window sections kept in their own files: the window's ordered,
 * thread-safe setter queue (apply runs on the GTK main thread while the window
 * exists; destroy always runs) and its event callback (main thread only). */
typedef void (*jsti_window_apply_fn)(gpointer data);
int32_t jsti_window_post(jsti_window_apply_fn apply, gpointer data, GDestroyNotify destroy);
void jsti_window_emit(gint32 event, const char *text, gint32 index);
struct _GtkEventControllerKey;
struct _GtkWindow;
void jsti_permissions_open(struct _GtkWindow *owner);
void jsti_permissions_close(void);
/* The window of allowed cloud AI providers, with a Withdraw button for each (LinuxCloudSharing.c). */
void jsti_cloud_sharing_open(struct _GtkWindow *owner);
void jsti_cloud_sharing_close(void);
int32_t jsti_permissions_self_test(struct _GtkWindow *owner, char *error, size_t capacity);
void jsti_api_keys_open(struct _GtkWindow *owner);
void jsti_api_keys_close(void);
void jsti_api_keys_set_idle(gboolean idle);
struct _GtkWidget *jsti_api_keys_group_new(struct _GtkWindow *owner);
int32_t jsti_api_keys_self_test(struct _GtkWindow *owner, char *error, size_t capacity);
typedef gboolean (*jsti_action_run_fn)(gint run, const char *page, gint slot);
struct _GtkWidget *jsti_action_shortcuts_group_new(struct _GtkWindow *owner);
struct _GtkWidget *jsti_selection_access_group_new(void);
gboolean jsti_action_shortcuts_key(struct _GtkEventControllerKey *controller,
    guint keyval, guint keycode, guint modifiers, struct _GtkWidget *focused, jsti_action_run_fn run);
void jsti_action_shortcuts_release(guint keycode);
void jsti_action_shortcuts_reset(void);
int32_t jsti_action_shortcuts_self_test(char *error, size_t capacity);
void jsti_hands_free_guard_start(void);
void jsti_hands_free_guard_stop(void);
int32_t jsti_hands_free_guard_self_test(char *error, size_t capacity);

/* LinuxLocalModels.c: the Local models group, built once with the window,
 * and its part of the window self-test. */
struct _GtkWidget *jsti_local_models_group_new(void);
struct _GtkWidget *jsti_local_cleanup_group_new(void);
int32_t jsti_local_models_self_test(char *error, size_t capacity);
void jsti_model_filters_add(struct _GtkWidget *group, void (*changed)(gboolean local, gboolean live));
void jsti_model_filters_select(gboolean local, gboolean live);
void jsti_model_filters_set_idle(gboolean idle);
gboolean jsti_model_filters_local(void);
gboolean jsti_model_filters_live(void);
gboolean jsti_model_filters_preferred_live(gboolean local);
int32_t jsti_model_filters_self_test(char *error, size_t capacity);

/* LinuxOpenRouterBrowser.c: Browse OpenRouter models… (#1618), a modal window
 * over the host's JSTIOpenRouterBrowserQuery. `purpose` is
 * JSTI_OPENROUTER_BROWSER_*; `selected_slot` is the picker's current choice.
 * Choose closes the window, then calls `chosen` with the row's slot. Main thread. */
typedef void (*jsti_openrouter_chosen_fn)(int32_t slot);
void jsti_openrouter_browser_open(struct _GtkWindow *owner, int32_t purpose, int32_t selected_slot,
                                  jsti_openrouter_chosen_fn chosen);
void jsti_openrouter_browser_close(void);
int32_t jsti_openrouter_browser_self_test(struct _GtkWindow *owner, char *error, size_t capacity);

/* LinuxSettingsSearch.c: the sidebar's settings search. Returns the entry over
 * a stack that shows `navigation` (the page list) or the results. Ctrl+F and
 * Ctrl+K call jsti_settings_search_focus. Main thread. */
struct _GtkWidget *jsti_settings_search_new(struct _GtkWidget *navigation);
void jsti_settings_search_focus(void);
int32_t jsti_settings_search_self_test(char *error, size_t capacity);

/* The iCloud sync group (LinuxCloudSync.c): built once for the window's
 * iCloud sync page, and exercised by the window self-test. */
struct _GtkWidget *jsti_cloud_sync_group_new(void);
int32_t jsti_cloud_sync_self_test(char *error, size_t capacity);
/* The Send from phone group (LinuxPhoneReceiver.c), shown on the same page. */
struct _GtkWidget *jsti_phone_receiver_group_new(void);
int32_t jsti_phone_receiver_self_test(char *error, size_t capacity);
/* General > System resources in use (LinuxSystemResources.c): built once for
 * the window's lifetime; its self-test runs with the window's. */
struct _GtkWidget *jsti_system_resources_group_new(void);
int32_t jsti_system_resources_self_test(char *error, size_t capacity);
struct _GtkWidget *jsti_raw_configuration_group_new(struct _GtkWindow *owner);
int32_t jsti_raw_configuration_self_test(char *error, size_t capacity);
struct _GtkWidget *jsti_history_filters_button_new(void);
struct _GtkWidget *jsti_profiles_page_new(void);
int32_t jsti_profiles_self_test(char *error, size_t capacity);
int32_t jsti_history_filters_self_test(char *error, size_t capacity);
gboolean jsti_history_filters_active(void);

struct _GtkWindow;
void jsti_troubleshooting_open(struct _GtkWindow *owner);
void jsti_troubleshooting_close(void);
int32_t jsti_troubleshooting_self_test(struct _GtkWindow *owner, char *error, size_t capacity);
void jsti_show_voice_sources(struct _GtkWindow *owner, const char *record, const char *history);
void jsti_voice_sources_close(void);
guint64 jsti_voice_provider_generation(void);
gboolean jsti_voice_provider_enter(guint64 generation);
void jsti_voice_provider_leave(void);
void jsti_show_voice_provider_credentials(struct _GtkWindow *owner, guint64 generation,
    const char *session, const char *epoch, const char *provider);
void jsti_voice_sources_show_fixture(struct _GtkWindow *owner);
int32_t jsti_voice_sources_save_snapshot(const char *path);
void jsti_voice_controls_show_fixture(struct _GtkWindow *owner);
int32_t jsti_voice_controls_save_snapshot(const char *path);
void jsti_voice_usage_show_fixture(struct _GtkWindow *owner);
int32_t jsti_voice_usage_save_snapshot(const char *path);

struct _GtkWidget;
struct _GtkWidget *jsti_voice_credentials_group_new(void);
void jsti_voice_credentials_set_idle(gboolean idle);
void jsti_voice_credentials_selection_changed(void);
void jsti_voice_credentials_selection_pending(void);
void jsti_voice_credentials_close(void);
int32_t jsti_voice_credentials_self_test(char *error, size_t capacity);
struct _GtkLabel;
struct _GtkWindow;
void jsti_comparison_open(struct _GtkWindow *parent);
int32_t jsti_comparison_self_test(struct _GtkWindow *parent, char *error, size_t capacity);
void jsti_comparison_screenshot_tour(struct _GtkWindow *parent, const char *directory);
int32_t jsti_widget_save_snapshot(struct _GtkWidget *widget, const char *path, gboolean opaque);

/* LinuxWindowStyle.c: the app's look, shared by every page. Colours follow
 * the Mac app's brand tokens and switch with the desktop's light or dark
 * style. Each builder returns a new floating widget. */
void jsti_style_install(void);
void jsti_desktop_palette_install(void);
int32_t jsti_desktop_palette_self_test(char *error, size_t capacity);
/* Canonical Mac artwork loaded once from the bundled hicolor theme. */
void jsti_app_icon_install(void);
void jsti_app_icon_clear(void);
struct _GtkWidget *jsti_brand_icon_new(int size);
/* Paints the app icon into a size x size square at the origin. */
struct _cairo;
void jsti_brand_icon_paint(struct _cairo *cr, double size);
/* A 620-pixel-wide window over `owner` that Escape closes, with a header bar;
 * `*column` receives its margined content column (LinuxToolWindow.c). */
struct _GtkWindow *jsti_tool_window_new(struct _GtkWindow *owner, const char *title, int height,
                                        struct _GtkWidget **column);
/* A scrolling page with centred content; `*content` receives its column. */
struct _GtkWidget *jsti_page_new(struct _GtkWidget **content);
/* Sets the AT-SPI name. GtkDropDown and labelled GtkButton point a labelled-by
 * relation at their visible text, which outranks GTK_ACCESSIBLE_PROPERTY_LABEL,
 * so that relation is cleared too. */
void jsti_accessible_set_name(struct _GtkWidget *widget, const char *name);
/* Announces through the widget's window. GTK drops an announcement from an
 * accessible whose AT context is not realised yet, which is true of most child
 * widgets until a screen reader has queried them; a shown window's always is. */
void jsti_accessible_announce(struct _GtkWidget *widget, const char *text, int priority);
void jsti_visual_density_apply(struct _GtkWidget *root, const JSTIVisualDensity *density);
int32_t jsti_visual_density_self_test(struct _GtkWidget *root);
/* A gradient header. `variant` is NULL (brand), "voice" or "settings".
 * `*chips` receives the row for jsti_chip_new; `*trailing` the top-right slot. */
struct _GtkWidget *jsti_hero_new(const char *variant, const char *title, const char *subtitle,
                                 struct _GtkWidget **chips, struct _GtkWidget **trailing);
/* An uppercase caption over a bold value, for a hero. */
struct _GtkWidget *jsti_chip_new(const char *label, struct _GtkLabel **value);
/* A rounded card with an icon tile and title; `*body` receives its content. */
struct _GtkWidget *jsti_card_new(const char *icon, const char *title, struct _GtkWidget **body);
/* A tinted statistic tile inside a card. */
struct _GtkWidget *jsti_stat_new(const char *label, struct _GtkLabel **value);
/* A History badge: `kind` is "created", "audio", "cost", "error" or "context". */
struct _GtkWidget *jsti_badge_new(const char *kind, const char *icon, const char *title, const char *value);

/* LinuxCapture.c: the latest microphone frame's loudness for the recording
 * HUD's meter, 0 at or below -50 dBFS to 1 at full scale. The pulse thread
 * publishes it with one atomic store per frame. */
void jsti_capture_publish_level(const int16_t *samples, size_t count);
double jsti_capture_level(void);

/* LinuxHUD.c: the recording HUD, on the main thread. `phase` is the shared
 * DesktopHUDState.Phase; `live` shows while recording. */
void jsti_hud_show(int phase, const char *headline, const char *subheadline, const char *live);
void jsti_hud_show_duration(int phase, const char *headline, const char *subheadline, const char *live,
                            int display_milliseconds);
void jsti_hud_show_presentation(int phase, const char *headline, const char *subheadline, const char *live,
                                int display_milliseconds, gboolean compact);
void jsti_hud_show_layout(int phase, const char *headline, const char *subheadline, const char *live,
                          int display_milliseconds, gboolean compact, gboolean expanded);
void jsti_hud_show_recording(int phase, const char *headline, const char *subheadline, const char *live,
                          int display_milliseconds, gboolean compact, gboolean expanded, const char *record_id);
gboolean jsti_hud_overlay_supported(void);
/* Redraws after a light or dark change; destroys the HUD with the window. */
void jsti_hud_destroy(void);
/* The HUD's card and shadow, when on screen, for snapshots; NULL otherwise. */
struct _GtkWidget *jsti_hud_card(void);
/* LinuxWindowPost.c: speaks a finished HUD phase through the main window where
 * no HUD window can be shown (Wayland), in place of the state-change status. */
void jsti_window_announce_phase(const char *text, gboolean urgent);
/* Checks the HUD never takes focus, sits at the bottom centre of the work
 * area on X11 and hides again. On Wayland it only checks nothing is shown. */
int32_t jsti_hud_self_test(char *error, size_t capacity);

/* LinuxTray.c: the StatusNotifierItem, like the Mac's menu bar extra, where
 * the desktop has a StatusNotifierWatcher (KDE, Ubuntu's GNOME, most others).
 * Main thread. `state` is JSTI_STATE_*; `summary` the Sessions, Recording
 * Time and Spend line. */
void jsti_tray_start(void);
/* LinuxWindowActions.c: 1 Start or Stop Recording (Cancel while working), 2 Open,
 * 3 Settings, 4 Quit. */
void jsti_window_tray_command(int command);
void jsti_tray_set_state(int32_t state, const char *summary);
void jsti_tray_stop(void);
int32_t jsti_tray_self_test(char *error, size_t capacity);

/* LinuxModelStream.c: a model file read on a thread of its own, so the speech
 * runtime, which holds its lock while whisper.cpp loads, never waits on the
 * file itself. `cancelled(data)` ends every wait early. */
typedef struct JSTIModelStream JSTIModelStream;
typedef gboolean (*jsti_stream_cancelled_fn)(gpointer data);
enum { JSTI_MODEL_STREAM_CHUNK = 1 << 20, JSTI_MODEL_STREAM_PREFIX = 2 << 20 };
/* Starts reading `path`; NULL (with `error`) when no reader could start. */
JSTIModelStream *jsti_model_stream_open(const char *path, char *error, size_t capacity);
/* Waits until `bytes` are buffered or the file ended or failed; FALSE when
 * cancelled first. */
gboolean jsti_model_stream_wait(JSTIModelStream *stream, size_t bytes, jsti_stream_cancelled_fn cancelled,
                                gpointer data);
/* Copies up to `size` bytes in order, waiting for the reader. Stops short at
 * the end of the file, on a read error, or, setting `*was_cancelled`, when it
 * would wait after cancellation. */
size_t jsti_model_stream_take(JSTIModelStream *stream, void *output, size_t size, jsti_stream_cancelled_fn cancelled,
                              gpointer data, gboolean *was_cancelled);
/* Why the stream failed, if it has: it could not open the path, the path was
 * a device or anything else that is neither a regular file nor a FIFO, or a
 * read failed. */
typedef enum {
    JSTI_MODEL_STREAM_OK,
    JSTI_MODEL_STREAM_UNOPENED,
    JSTI_MODEL_STREAM_NOT_A_FILE,
    JSTI_MODEL_STREAM_READ_ERROR
} JSTIModelStreamFailure;
JSTIModelStreamFailure jsti_model_stream_failure(JSTIModelStream *stream);
/* Stops the reader at its next step and drops the caller's reference. */
void jsti_model_stream_close(JSTIModelStream *stream);

#endif
