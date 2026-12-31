#include <gtk/gtk.h>
#include <pango/pangocairo.h>

// Macros and inline helpers Swift can't use directly.

static inline gulong pcc_signal_connect(gpointer instance, const char *signal, GCallback handler, gpointer data,
                                        GClosureNotify destroy) {
    return g_signal_connect_data(instance, signal, handler, data, destroy, (GConnectFlags)0);
}

static inline GType pcc_type_file_list(void) { return GDK_TYPE_FILE_LIST; }
static inline GType pcc_type_string(void) { return G_TYPE_STRING; }
static inline GType pcc_type_boolean(void) { return G_TYPE_BOOLEAN; }
static inline GType pcc_type_object(void) { return G_TYPE_OBJECT; }
static inline GType pcc_type_file_filter(void) { return GTK_TYPE_FILE_FILTER; }
static inline const guint pcc_current_time(void) { return GDK_CURRENT_TIME; }
