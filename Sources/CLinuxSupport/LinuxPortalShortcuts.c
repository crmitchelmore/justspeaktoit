/* GlobalShortcuts binds the primary and all extra dictation keys together. */
#include "LinuxPortalInternal.h"
#include <X11/Xlib.h>

#define PRIMARY_ID "toggle-dictation"

/* The bound session; portal thread only. */
static struct {
    gchar *session;
    guint activated;
    guint deactivated;
    jsti_hotkey_fn callback;
    void *context;
    GHashTable *assigned, *held;
} shortcuts;

static void shortcut_signal(
    GDBusConnection *bus, const gchar *sender, const gchar *path, const gchar *interface, const gchar *signal,
    GVariant *parameters, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)data;
    const gchar *session = NULL, *identifier = NULL;
    guint64 timestamp = 0;
    g_variant_get(parameters, "(&o&st@a{sv})", &session, &identifier, &timestamp, NULL);
    if (g_strcmp0(session, shortcuts.session) != 0 || !g_hash_table_contains(shortcuts.assigned, identifier)) return;
    if (g_strcmp0(signal, "Activated") == 0) {
        if (g_hash_table_add(shortcuts.held, g_strdup(identifier)) && g_hash_table_size(shortcuts.held) == 1)
            shortcuts.callback(1, shortcuts.context);
    } else if (g_hash_table_remove(shortcuts.held, identifier) && g_hash_table_size(shortcuts.held) == 0) {
        shortcuts.callback(0, shortcuts.context);
    }
}

typedef struct ShortcutRequest {
    JSTIDictationShortcut *rows;
    size_t count;
    jsti_hotkey_fn callback;
    void *context;
} ShortcutRequest;

static void shortcuts_stop_on_thread(Portal *state) {
    if (shortcuts.activated != 0) g_dbus_connection_signal_unsubscribe(state->bus, shortcuts.activated);
    if (shortcuts.deactivated != 0) {
        g_dbus_connection_signal_unsubscribe(state->bus, shortcuts.deactivated);
    }
    shortcuts.activated = shortcuts.deactivated = 0;
    portal_close_session(state, shortcuts.session);
    g_clear_pointer(&shortcuts.session, g_free);
    g_clear_pointer(&shortcuts.assigned, g_hash_table_unref);
    g_clear_pointer(&shortcuts.held, g_hash_table_unref);
    shortcuts.callback = NULL;
    shortcuts.context = NULL;
}

static GHashTable *bind_shortcuts(Portal *state, const gchar *session, GHashTable *requested,
    char *error, size_t capacity) {
    GVariantBuilder bindings, arguments, options;
    g_variant_builder_init(&bindings, G_VARIANT_TYPE("a(sa{sv})"));
    GHashTableIter items;
    gpointer id, value;
    g_hash_table_iter_init(&items, requested);
    while (g_hash_table_iter_next(&items, &id, &value)) {
        JSTIDictationShortcut *row = value;
        const char *name = XKeysymToString(row->keysym);
        if (!name) continue;
        g_autofree gchar *trigger = g_strdup_printf("%s%s%s%s",
            row->modifiers & ControlMask ? "CTRL+" : "", row->modifiers & Mod1Mask ? "ALT+" : "",
            row->modifiers & ShiftMask ? "SHIFT+" : "", name);
        g_autofree gchar *description = g_str_equal(id, PRIMARY_ID) ? g_strdup("Start or stop dictation")
            : g_strdup_printf("Start or stop dictation (%s)", trigger);
        GVariantBuilder shortcut;
        g_variant_builder_init(&shortcut, G_VARIANT_TYPE_VARDICT);
        g_variant_builder_add(&shortcut, "{sv}", "description", g_variant_new_string(description));
        g_variant_builder_add(&shortcut, "{sv}", "preferred_trigger", g_variant_new_string(trigger));
        g_variant_builder_add(&bindings, "(s@a{sv})", (const char *)id, g_variant_builder_end(&shortcut));
    }
    g_variant_builder_init(&arguments, G_VARIANT_TYPE_TUPLE);
    g_variant_builder_add(&arguments, "o", session);
    g_variant_builder_add_value(&arguments, g_variant_builder_end(&bindings));
    g_variant_builder_add(&arguments, "s", "");
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    GVariant *results = portal_request(
        state, SHORTCUTS_INTERFACE, "BindShortcuts", &arguments, &options, DIALOG_TIMEOUT_MS, error, capacity);
    if (results == NULL) return NULL;
    GHashTable *assigned = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    GVariant *bound = g_variant_lookup_value(results, "shortcuts", G_VARIANT_TYPE("a(sa{sv})"));
    if (bound != NULL) {
        GVariantIter iterator;
        const gchar *identifier = NULL;
        GVariant *properties = NULL;
        g_variant_iter_init(&iterator, bound);
        while (g_variant_iter_next(&iterator, "(&s@a{sv})", &identifier, &properties)) {
            if (g_hash_table_contains(requested, identifier)) {
                const gchar *description = NULL;
                g_variant_lookup(properties, "trigger_description", "&s", &description);
                g_hash_table_insert(assigned, g_strdup(identifier), g_strdup(description ? description : ""));
            }
            g_variant_unref(properties);
        }
        g_variant_unref(bound);
    }
    g_variant_unref(results);
    return assigned;
}

static gboolean removed(gpointer key, gpointer value, gpointer requested) {
    (void)value;
    return !g_hash_table_contains(requested, key);
}

static int32_t shortcuts_start_work(Portal *state, gpointer data, char *error, size_t capacity) {
    ShortcutRequest *request = data;
    g_autoptr(GHashTable) requested = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    for (size_t i = 0; i < request->count; ++i) {
        JSTIDictationShortcut *row = request->rows + i;
        /* Stable across removal or reordering of neighbouring keys. */
        gchar *id = i == 0 ? g_strdup(PRIMARY_ID) :
            g_strdup_printf("dictation-%u-%u", row->modifiers, row->keysym);
        g_hash_table_insert(requested, id, row);
    }
    /* Retire removed keys even if the new consent dialog is cancelled. */
    if (shortcuts.assigned) {
        g_hash_table_foreach_remove(shortcuts.assigned, removed, requested);
        if (g_hash_table_foreach_remove(shortcuts.held, removed, requested) && !g_hash_table_size(shortcuts.held))
            shortcuts.callback(-1, shortcuts.context);
    }
    g_autofree gchar *session = portal_create_session(state, SHORTCUTS_INTERFACE, error, capacity);
    g_autoptr(GHashTable) assigned = session ? bind_shortcuts(state, session, requested, error, capacity) : NULL;
    gboolean keep_primary = shortcuts.assigned && g_hash_table_contains(shortcuts.assigned, PRIMARY_ID);
    if (assigned && g_hash_table_size(assigned) && (!keep_primary || g_hash_table_contains(assigned, PRIMARY_ID))) {
        if (shortcuts.held && g_hash_table_size(shortcuts.held)) shortcuts.callback(-1, shortcuts.context);
        shortcuts_stop_on_thread(state);
        shortcuts.session = g_steal_pointer(&session);
        shortcuts.assigned = g_steal_pointer(&assigned);
        shortcuts.held = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
        shortcuts.callback = request->callback;
        shortcuts.context = request->context;
        shortcuts.activated = g_dbus_connection_signal_subscribe(
            state->bus, PORTAL_BUS_NAME, SHORTCUTS_INTERFACE, "Activated", PORTAL_PATH, NULL,
            G_DBUS_SIGNAL_FLAGS_NONE, shortcut_signal, NULL, NULL);
        shortcuts.deactivated = g_dbus_connection_signal_subscribe(
            state->bus, PORTAL_BUS_NAME, SHORTCUTS_INTERFACE, "Deactivated", PORTAL_PATH, NULL,
            G_DBUS_SIGNAL_FLAGS_NONE, shortcut_signal, NULL, NULL);
    } else {
        portal_close_session(state, session);
        if (assigned) jsti_set_error(error, capacity, "The desktop did not assign the requested shortcuts.");
        if (!shortcuts.assigned) return -1;
    }
    GHashTableIter items;
    gpointer id, value;
    g_hash_table_iter_init(&items, requested);
    while (g_hash_table_iter_next(&items, &id, &value)) {
        JSTIDictationShortcut *row = value;
        const gchar *description = g_hash_table_lookup(shortcuts.assigned, id);
        row->assigned = description != NULL;
        row->detail = g_strdup(description ? description :
            (error[0] ? error : "The desktop did not assign this shortcut."));
    }
    return 0;
}

int32_t jsti_shortcuts_start(JSTIDictationShortcut *rows, size_t count, jsti_hotkey_fn callback,
    void *context, char *error, size_t capacity) {
    if (!rows || !count || !callback) {
        jsti_set_error(error, capacity, "The dictation shortcut group is invalid.");
        return -1;
    }
    ShortcutRequest request = { .rows = rows, .count = count, .callback = callback, .context = context };
    return portal_run(shortcuts_start_work, &request, error, capacity);
}

static int32_t shortcuts_stop_work(Portal *state, gpointer data, char *error, size_t capacity) {
    (void)data; (void)error; (void)capacity;
    shortcuts_stop_on_thread(state);
    return 0;
}

void jsti_shortcuts_stop(void) {
    if (!portal_started()) return;
    char error[128];
    portal_run(shortcuts_stop_work, NULL, error, sizeof error);
}
