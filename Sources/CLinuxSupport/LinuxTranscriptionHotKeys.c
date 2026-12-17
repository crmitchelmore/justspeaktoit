#include "LinuxWindowOutputPage.h"

typedef struct {
    uint64_t revision;
    GArray *rows, *keys;
    gchar **titles, **names;
    JSTITranscriptionEditCallback callback;
    void *context;
} Choices;

static struct {
    GtkWidget *group;
    AdwComboRow *selection, *key;
    GtkCheckButton *ctrl, *alt, *shift;
    GtkButton *save, *remove;
    GtkLabel *notice;
    Choices *choices;
    gboolean loading;
} editor;

static void choices_free(gpointer data) {
    Choices *choices = data;
    g_array_unref(choices->rows);
    g_array_unref(choices->keys);
    g_strfreev(choices->titles);
    g_strfreev(choices->names);
    g_free(choices);
}

void transcription_hotkeys_set_idle(gboolean idle) {
    if (editor.group != NULL) gtk_widget_set_sensitive(editor.group, idle && editor.choices != NULL);
}

static void selected(GObject *object, GParamSpec *spec, gpointer data) {
    (void)object; (void)spec; (void)data;
    Choices *choices = editor.choices;
    if (editor.loading || choices == NULL) return;
    guint index = adw_combo_row_get_selected(editor.selection);
    const JSTITranscriptionHotKey *row = index > 0 && index <= choices->rows->len
        ? &g_array_index(choices->rows, JSTITranscriptionHotKey, index - 1) : NULL;
    gtk_check_button_set_active(editor.ctrl, row != NULL && (row->modifiers & 2));
    gtk_check_button_set_active(editor.alt, row != NULL && (row->modifiers & 1));
    gtk_check_button_set_active(editor.shift, row != NULL && (row->modifiers & 4));
    guint key = 0;
    for (guint i = 0; row != NULL && i < choices->keys->len; ++i)
        if (g_array_index(choices->keys, JSTITranscriptionHotKey, i).virtual_key == row->virtual_key) key = i + 1;
    adw_combo_row_set_selected(editor.key, key);
    gtk_button_set_label(editor.save, row == NULL ? "Add hotkey" : "Save hotkey");
    gtk_widget_set_sensitive(GTK_WIDGET(editor.remove), row != NULL);
    gtk_label_set_text(editor.notice, row == NULL ? "" : choices->titles[index]);
}

static void submit(GtkButton *button, gpointer data) {
    (void)data;
    Choices *choices = editor.choices;
    if (choices == NULL || ui.state != JSTI_STATE_IDLE) return;
    guint selection = adw_combo_row_get_selected(editor.selection);
    if (selection > choices->rows->len) return;
    JSTITranscriptionEdit edit = { .revision = choices->revision, .index = (int32_t)selection - 1 };
    char error[512] = { 0 };
    if (button != editor.remove) {
        guint key = adw_combo_row_get_selected(editor.key);
        if (key == 0 || key > choices->keys->len) {
            g_strlcpy(error, "Choose a key first.", sizeof error);
        } else {
            edit.virtual_key = g_array_index(choices->keys, JSTITranscriptionHotKey, key - 1).virtual_key;
            edit.modifiers = (gtk_check_button_get_active(editor.alt) ? 1u : 0u) |
                (gtk_check_button_get_active(editor.ctrl) ? 2u : 0u) |
                (gtk_check_button_get_active(editor.shift) ? 4u : 0u);
        }
    }
    if (error[0] == '\0' && choices->callback(edit, choices->context, error, sizeof error) == 0) {
        gtk_label_set_text(editor.notice, "Saving hotkeys…");
        return;
    }
    if (error[0] == '\0') g_strlcpy(error, "Could not change this hotkey.", sizeof error);
    gtk_label_set_text(editor.notice, error);
    jsti_accessible_announce(editor.group, error, 1);
}

static void set_options(AdwComboRow *row, gchar **items) {
    GtkStringList *model = gtk_string_list_new((const char *const *)items);
    adw_combo_row_set_model(row, G_LIST_MODEL(model));
    g_object_unref(model);
}

static void apply(gpointer data) {
    Choices *choices = data;
    gboolean same = editor.choices != NULL && editor.choices->revision == choices->revision;
    guint index = same ? adw_combo_row_get_selected(editor.selection) : 0;
    editor.loading = TRUE;
    editor.choices = choices;
    g_object_set_data_full(G_OBJECT(editor.group), "jsti-transcription-hotkeys", choices, choices_free);
    set_options(editor.selection, choices->titles);
    adw_combo_row_set_selected(editor.selection, index);
    if (!same) set_options(editor.key, choices->names);
    editor.loading = FALSE;
    if (!same) selected(NULL, NULL, NULL);
    else gtk_label_set_text(editor.notice, index == 0 ? "" : choices->titles[index]);
    transcription_hotkeys_set_idle(ui.state == JSTI_STATE_IDLE);
}

static void apply_choices(gpointer data) {
    Choices **pending = data;
    apply(g_steal_pointer(pending));
}

static void free_pending(gpointer data) {
    Choices **pending = data;
    if (*pending != NULL) choices_free(*pending);
    g_free(pending);
}

int32_t jsti_window_set_transcription_hotkeys(uint64_t revision, const JSTITranscriptionHotKey *rows, size_t count,
    const JSTITranscriptionHotKey *keys, size_t key_count, JSTITranscriptionEditCallback callback, void *context) {
    if ((count && !rows) || count > G_MAXINT32 || !keys || !key_count || key_count > G_MAXINT32 || !callback) return -1;
    Choices *choices = g_new0(Choices, 1);
    choices->revision = revision;
    choices->callback = callback;
    choices->context = context;
    choices->rows = g_array_new(FALSE, FALSE, sizeof(JSTITranscriptionHotKey));
    choices->keys = g_array_new(FALSE, FALSE, sizeof(JSTITranscriptionHotKey));
    choices->titles = g_new0(gchar *, count + 2);
    choices->names = g_new0(gchar *, key_count + 2);
    choices->titles[0] = g_strdup("Add a new hotkey");
    choices->names[0] = g_strdup("Choose a key");
    for (size_t i = 0; i < count + key_count; ++i) {
        JSTITranscriptionHotKey item = i < count ? rows[i] : keys[i - count];
        if (item.title == NULL || !g_utf8_validate(item.title, -1, NULL)) { choices_free(choices); return -1; }
        item.title = g_strdup(item.title);
        if (i < count) choices->titles[i + 1] = (gchar *)item.title;
        else choices->names[i - count + 1] = (gchar *)item.title;
        g_array_append_val(i < count ? choices->rows : choices->keys, item);
    }
    Choices **pending = g_new(Choices *, 1);
    *pending = choices;
    return jsti_window_post(apply_choices, pending, free_pending);
}

GtkWidget *transcription_hotkeys_group(void) {
    editor.group = group("Additional Transcription Hotkeys");
    AdwPreferencesGroup *section = ADW_PREFERENCES_GROUP(editor.group);
    adw_preferences_group_set_description(section, "These use the same activation and timing as the primary shortcut. "
        "Use Ctrl or Alt with a key, or F13-F24 or Insert alone. On Wayland, your desktop chooses the actual shortcuts.");
    editor.selection = ADW_COMBO_ROW(adw_combo_row_new());
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(editor.selection), "Additional hotkey");
    adw_combo_row_set_use_subtitle(editor.selection, TRUE);
    g_signal_connect(editor.selection, "notify::selected", G_CALLBACK(selected), NULL);
    adw_preferences_group_add(section, GTK_WIDGET(editor.selection));
    editor.key = ADW_COMBO_ROW(adw_combo_row_new());
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(editor.key), "Transcription key");
    adw_combo_row_set_enable_search(editor.key, TRUE);
    adw_preferences_group_add(section, GTK_WIDGET(editor.key));
    GtkWidget *controls = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12);
    editor.ctrl = GTK_CHECK_BUTTON(gtk_check_button_new_with_label("Ctrl"));
    editor.alt = GTK_CHECK_BUTTON(gtk_check_button_new_with_label("Alt"));
    editor.shift = GTK_CHECK_BUTTON(gtk_check_button_new_with_label("Shift"));
    editor.save = GTK_BUTTON(gtk_button_new_with_label("Add hotkey"));
    editor.remove = GTK_BUTTON(gtk_button_new_with_label("Remove hotkey"));
    g_signal_connect(editor.save, "clicked", G_CALLBACK(submit), NULL);
    g_signal_connect(editor.remove, "clicked", G_CALLBACK(submit), NULL);
    gtk_box_append(GTK_BOX(controls), GTK_WIDGET(editor.ctrl));
    gtk_box_append(GTK_BOX(controls), GTK_WIDGET(editor.alt));
    gtk_box_append(GTK_BOX(controls), GTK_WIDGET(editor.shift));
    gtk_box_append(GTK_BOX(controls), GTK_WIDGET(editor.save));
    gtk_box_append(GTK_BOX(controls), GTK_WIDGET(editor.remove));
    adw_preferences_group_add(section, controls);
    editor.notice = GTK_LABEL(gtk_label_new(NULL));
    gtk_label_set_wrap(editor.notice, TRUE);
    gtk_label_set_xalign(editor.notice, 0);
    adw_preferences_group_add(section, GTK_WIDGET(editor.notice));
    transcription_hotkeys_set_idle(FALSE);
    return editor.group;
}
