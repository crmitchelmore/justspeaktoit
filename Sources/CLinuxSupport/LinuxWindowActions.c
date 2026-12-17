/* Window actions: the event callback, recording, cancel and copy, and the
 * refresh that asks every page to follow the window state. */
#include "LinuxWindowInternal.h"
#include "LinuxWindowDashboardPage.h"
#include "LinuxWindowDashboardState.h"
#include "LinuxWindowHistoryPage.h"
#include "LinuxWindowModelsPage.h"
#include "LinuxWindowOutputPage.h"
#include "LinuxWindowStoragePage.h"

void emit(gint32 event, const char *text, gint32 index) {
    if (ui.callback != NULL && !ui.suppress) ui.callback(event, text != NULL ? text : "", index, ui.context);
}

/* Every page's actions follow the window state; each page refreshes its own. */
void refresh_actions(void) {
    gboolean idle = ui.state == JSTI_STATE_IDLE;
    jsti_action_shortcut_editor_set_idle(idle);
    transcription_hotkeys_set_idle(idle);
    jsti_api_keys_set_idle(idle);
    gchar *text = displayed_transcript();
    gboolean has_text = text != NULL && text[0] != '\0';
    g_free(text);
    gboolean copyable = has_text && !cleanup_preview_visible();
    gboolean recording = ui.state == JSTI_STATE_RECORDING;
    dashboard_refresh_actions(ui.state, copyable);
    /* Disabling the focused header button would leave keyboard focus nowhere until the work finishes. */
    static gboolean header_refocus;
    GtkWidget *header = GTK_WIDGET(ui.header_record);
    if (ui.state == JSTI_STATE_WORKING && gtk_root_get_focus(GTK_ROOT(ui.window)) == header) {
        header_refocus = TRUE;
        if (ui.page == JSTI_PAGE_DASHBOARD) gtk_widget_grab_focus(GTK_WIDGET(dashboard_page()->cancel));
    }
    gtk_widget_set_sensitive(header, ui.state != JSTI_STATE_WORKING);
    if (ui.state != JSTI_STATE_WORKING && header_refocus) {
        header_refocus = FALSE;
        GtkWidget *focus = gtk_root_get_focus(GTK_ROOT(ui.window));
        if (focus == NULL || focus == GTK_WIDGET(dashboard_page()->record)) gtk_widget_grab_focus(header);
    }
    adw_button_content_set_label(ADW_BUTTON_CONTENT(gtk_button_get_child(ui.header_record)),
                                 recording ? "Stop" : "Record");
    adw_button_content_set_icon_name(ADW_BUTTON_CONTENT(gtk_button_get_child(ui.header_record)),
                                     recording ? "media-playback-stop-symbolic" : "audio-input-microphone-symbolic");
    if (recording) gtk_widget_add_css_class(GTK_WIDGET(ui.header_record), "destructive-action");
    else gtk_widget_remove_css_class(GTK_WIDGET(ui.header_record), "destructive-action");
    /* Speaks the presented record's displayed text, so it needs both. */
    gboolean voices = read_aloud_has_voices();
    gboolean readable = idle && history_selection_presented() && has_text && voices;
    refresh_history_actions(idle, has_text, copyable, readable);
    voice_page_refresh_actions(idle, readable, voices);
    jsti_voice_credentials_set_idle(idle);
    read_aloud_refresh_actions(idle);
    storage_refresh_actions(idle);
    refresh_migration_restore();
    models_refresh_actions(idle);
    refresh_setup();
}

/* ------------------------------------------------------------ callbacks */

void on_record(GtkButton *button, gpointer data) {
    (void)data;
    guint source = button == dashboard_page()->record ? gtk_drop_down_get_selected(dashboard_page()->recording_source) : 0;
    const char *device = selected_microphone();
    g_autofree gchar *mixed = NULL;
    if (source == 1) device = "@DEFAULT_MONITOR@";
    if (source == 2) device = mixed = g_strconcat("@JSTI_BOTH@", device, NULL);
    emit(JSTI_EVENT_TOGGLE_RECORDING, device, selected_model_slot());
}

/* A command from the status notifier's menu (LinuxTray.c). */
void jsti_window_tray_command(int command) {
    if (ui.window == NULL) return;
    switch (command) {
    case 1:
        if (ui.state == JSTI_STATE_WORKING) emit(JSTI_EVENT_CANCEL, "", 0);
        else emit(JSTI_EVENT_TOGGLE_RECORDING, selected_microphone(), selected_model_slot());
        break;
    case 3: show_page(JSTI_PAGE_GENERAL); gtk_window_present(ui.window); break;
    case 4: gtk_window_close(ui.window); break;
    default: gtk_window_present(ui.window); break;
    }
}

void on_cancel(GtkButton *button, gpointer data) {
    (void)button; (void)data;
    retire_cleanup_preview();
    emit(JSTI_EVENT_CANCEL, "", 0);
}

void on_copy(GtkButton *button, gpointer data) {
    (void)button; (void)data;
    if (cleanup_preview_visible()) return;
    emit(JSTI_EVENT_COPY, "", 0);
}

