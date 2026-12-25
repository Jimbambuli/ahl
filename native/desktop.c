// ahl_desktop SOCKET: the desktop's D-Bus for the broker in the device ART (ahl.DesktopBridge), which cannot load GIO. A process of the desktop's side,
// started by the broker: it connects to the socket the broker listens on and ends with it. One thread; calls into the bus are answered as they return.
// A frame each way (little endian): u32 length of the body, u32 id, u32 code, u32 descriptors (at most MAX_FDS, SCM_RIGHTS with the frame's first byte), the body.
// The broker's operations (CONNECT ...) are answered with the code 0 and their id; signals, name changes and calls to exported objects (ON_*) come with id 0.
// Connections and registrations have the numbers the broker gave them, so that it can make them again in a new helper.
// Values in a body are a byte stream:
//   to the bus, by D-Bus type: b u8; y n q i u x t i64; h i32 (index into the operation's descriptors); d f64; s o g string;
//     v string (its type) + value; ay i32 n + bytes; a{..} and other arrays i32 n + entries/elements; (..) the members.
//   from the bus, tagged: 'N' none, 'b' u8, 'i' i32 (y n q i), 'l' i64 (u x t), 'd' f64, 's' string, 'B' bytes, 'L' i32 n +
//     values, 'M' i32 n + key/value, 'T' i32 n + values, 'h' i32 index into the descriptors sent along.
//   string: i32 length (-1: null) + UTF-8. A result starts with 'R', an error with 'E' + name + message.
#include <errno.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <glib-unix.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

enum { CONNECT = 1, CLOSE, CALL, SUBSCRIBE, UNSUBSCRIBE, WATCH, EXPORT, UNEXPORT, EXPORT_SUBTREE, UNEXPORT_SUBTREE, UNIQUE_NAME,
       REPLY, ERROR, EMIT };
enum { ANSWER = 0, ON_SIGNAL = 101, ON_NAME, ON_CALL };
#define MAX_FDS 64u               // what one read of the broker's takes (LocalSocket)
#define MAX_BODY (128u << 20)     // D-Bus' own limit of a message

typedef struct { GByteArray* b; GArray* fds; } Out;   // fds: int32_t, owned (closed by the caller after sending)
typedef struct { const uint8_t* p; uint32_t n, at; const int32_t* fds; uint32_t nfds; gboolean bad; } In;

static void put(Out* o, const void* v, uint32_t n) { g_byte_array_append(o->b, v, n); }
static void putU8(Out* o, uint8_t v) { put(o, &v, 1); }
static void putI32(Out* o, int32_t v) { put(o, &v, 4); }
static void putI64(Out* o, int64_t v) { put(o, &v, 8); }
static void putStr(Out* o, const char* s) {
  if (!s) { putI32(o, -1); return; }
  uint32_t n = strlen(s); putI32(o, (int32_t) n); put(o, s, n);
}
static const uint8_t* take(In* i, uint32_t n) {
  if (i->bad || i->n - i->at < n) { i->bad = TRUE; return NULL; }
  const uint8_t* r = i->p + i->at; i->at += n; return r;
}
static uint8_t getU8(In* i) { const uint8_t* p = take(i, 1); return p ? *p : 0; }
static int32_t getI32(In* i) { int32_t v = 0; const uint8_t* p = take(i, 4); if (p) memcpy(&v, p, 4); return v; }
static int64_t getI64(In* i) { int64_t v = 0; const uint8_t* p = take(i, 8); if (p) memcpy(&v, p, 8); return v; }
static double getF64(In* i) { double v = 0; const uint8_t* p = take(i, 8); if (p) memcpy(&v, p, 8); return v; }
static char* getStr(In* i) {   // g_free; NULL for null
  int32_t n = getI32(i);
  if (n < 0) return NULL;
  const uint8_t* p = take(i, (uint32_t) n);
  return p ? g_strndup((const char*) p, (gsize) n) : g_strdup("");
}

// ---- GVariant -> stream
static void fromBus(Out* o, GVariant* v, GUnixFDList* fds) {
  switch (g_variant_classify(v)) {
    case G_VARIANT_CLASS_BOOLEAN: putU8(o, 'b'); putU8(o, g_variant_get_boolean(v) ? 1 : 0); return;
    case G_VARIANT_CLASS_BYTE: putU8(o, 'i'); putI32(o, g_variant_get_byte(v)); return;
    case G_VARIANT_CLASS_INT16: putU8(o, 'i'); putI32(o, g_variant_get_int16(v)); return;
    case G_VARIANT_CLASS_UINT16: putU8(o, 'i'); putI32(o, g_variant_get_uint16(v)); return;
    case G_VARIANT_CLASS_INT32: putU8(o, 'i'); putI32(o, g_variant_get_int32(v)); return;
    case G_VARIANT_CLASS_HANDLE: {
      int32_t fd = fds ? g_unix_fd_list_get(fds, g_variant_get_handle(v), NULL) : -1;   // duplicated
      if (fd < 0) { putU8(o, 'i'); putI32(o, -1); return; }
      putU8(o, 'h'); putI32(o, (int32_t) o->fds->len); g_array_append_val(o->fds, fd); return;
    }
    case G_VARIANT_CLASS_UINT32: putU8(o, 'l'); putI64(o, g_variant_get_uint32(v)); return;
    case G_VARIANT_CLASS_INT64: putU8(o, 'l'); putI64(o, g_variant_get_int64(v)); return;
    case G_VARIANT_CLASS_UINT64: putU8(o, 'l'); putI64(o, (int64_t) g_variant_get_uint64(v)); return;
    case G_VARIANT_CLASS_DOUBLE: { double d = g_variant_get_double(v); putU8(o, 'd'); put(o, &d, 8); return; }
    case G_VARIANT_CLASS_STRING: case G_VARIANT_CLASS_OBJECT_PATH: case G_VARIANT_CLASS_SIGNATURE:
      putU8(o, 's'); putStr(o, g_variant_get_string(v, NULL)); return;
    case G_VARIANT_CLASS_VARIANT: { GVariant* i = g_variant_get_variant(v); fromBus(o, i, fds); g_variant_unref(i); return; }
    case G_VARIANT_CLASS_MAYBE: { GVariant* i = g_variant_get_maybe(v); if (i) { fromBus(o, i, fds); g_variant_unref(i); } else putU8(o, 'N'); return; }
    case G_VARIANT_CLASS_ARRAY: {
      const GVariantType* t = g_variant_get_type(v);
      if (g_variant_type_equal(t, G_VARIANT_TYPE_BYTESTRING)) {
        gsize n; const uint8_t* b = g_variant_get_fixed_array(v, &n, 1);
        putU8(o, 'B'); putI32(o, (int32_t) n); put(o, b, (uint32_t) n); return;
      }
      gboolean map = g_variant_type_is_dict_entry(g_variant_type_element(t));
      gsize n = g_variant_n_children(v);
      putU8(o, map ? 'M' : 'L'); putI32(o, (int32_t) n);
      for (gsize i = 0; i < n; i++) {
        GVariant* c = g_variant_get_child_value(v, i);
        if (map) {
          GVariant *k = g_variant_get_child_value(c, 0), *x = g_variant_get_child_value(c, 1);
          fromBus(o, k, fds); fromBus(o, x, fds); g_variant_unref(k); g_variant_unref(x);
        } else fromBus(o, c, fds);
        g_variant_unref(c);
      }
      return;
    }
    case G_VARIANT_CLASS_TUPLE: case G_VARIANT_CLASS_DICT_ENTRY: {
      gsize n = g_variant_n_children(v);
      putU8(o, 'T'); putI32(o, (int32_t) n);
      for (gsize i = 0; i < n; i++) { GVariant* c = g_variant_get_child_value(v, i); fromBus(o, c, fds); g_variant_unref(c); }
      return;
    }
  }
  putU8(o, 'N');
}

// ---- stream -> GVariant, by type; NULL if the stream does not fit the type
static GVariant* toBus(In* i, const GVariantType* t, GUnixFDList* fds) {
  char c = *g_variant_type_peek_string(t);
  switch (c) {
    case 'b': return g_variant_new_boolean(getU8(i) != 0);
    case 'd': return g_variant_new_double(getF64(i));
    case 's': case 'o': case 'g': {
      char* s = getStr(i);
      if (!s) s = g_strdup("");
      GVariant* r = c == 's' ? g_variant_new_string(s) : c == 'o' && g_variant_is_object_path(s) ? g_variant_new_object_path(s)
          : c == 'g' && g_variant_is_signature(s) ? g_variant_new_signature(s) : NULL;
      if (!r) i->bad = TRUE;
      g_free(s);
      return r;
    }
    case 'v': {
      char* s = getStr(i);
      GVariant* r = s && g_variant_type_string_is_valid(s) ? toBus(i, G_VARIANT_TYPE(s), fds) : NULL;
      if (!r) i->bad = TRUE;
      g_free(s);
      return r ? g_variant_new_variant(r) : NULL;
    }
    case 'a': {
      int32_t n = getI32(i);
      if (n < 0) { i->bad = TRUE; return NULL; }
      if (g_variant_type_equal(t, G_VARIANT_TYPE_BYTESTRING)) {
        const uint8_t* b = take(i, (uint32_t) n);
        return b ? g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, b, (gsize) n, 1) : NULL;
      }
      const GVariantType* el = g_variant_type_element(t);
      GVariantBuilder w;
      g_variant_builder_init(&w, t);
      for (int32_t k = 0; k < n && !i->bad; k++) {
        GVariant* x;
        if (g_variant_type_is_dict_entry(el)) {
          GVariant* key = toBus(i, g_variant_type_key(el), fds);
          GVariant* val = key ? toBus(i, g_variant_type_value(el), fds) : NULL;
          if (!val) { if (key) g_variant_unref(g_variant_ref_sink(key)); break; }
          x = g_variant_new_dict_entry(key, val);
        } else if (!(x = toBus(i, el, fds))) break;
        g_variant_builder_add_value(&w, x);
      }
      if (i->bad) { g_variant_builder_clear(&w); return NULL; }
      return g_variant_builder_end(&w);
    }
    case '(': {
      GVariantBuilder w;
      g_variant_builder_init(&w, t);
      for (const GVariantType* m = g_variant_type_first(t); m && !i->bad; m = g_variant_type_next(m)) {
        GVariant* x = toBus(i, m, fds);
        if (!x) break;
        g_variant_builder_add_value(&w, x);
      }
      if (i->bad) { g_variant_builder_clear(&w); return NULL; }
      return g_variant_builder_end(&w);
    }
    case 'h': {
      int32_t k = getI32(i);
      if (k < 0 || (uint32_t) k >= i->nfds) { i->bad = TRUE; return NULL; }
      return g_variant_new_handle(g_unix_fd_list_append(fds, i->fds[k], NULL));   // duplicated
    }
  }
  int64_t n = getI64(i);
  switch (c) {
    case 'y': return g_variant_new_byte((guchar) n);
    case 'n': return g_variant_new_int16((gint16) n);
    case 'q': return g_variant_new_uint16((guint16) n);
    case 'i': return g_variant_new_int32((gint32) n);
    case 'u': return g_variant_new_uint32((guint32) n);
    case 'x': return g_variant_new_int64(n);
    case 't': return g_variant_new_uint64((guint64) n);
  }
  i->bad = TRUE;
  return NULL;
}
/** the parameters of a call, reply or signal: a tuple of type "(sig)" from the stream */
static GVariant* params(In* i, const char* sig, GUnixFDList* fds) {
  char* t = g_strdup_printf("(%s)", sig ? sig : "");
  GVariant* r = g_variant_type_string_is_valid(t) ? toBus(i, G_VARIANT_TYPE(t), fds) : NULL;
  g_free(t);
  if (r && i->bad) { g_variant_unref(g_variant_ref_sink(r)); r = NULL; }
  return r;
}

static void putErr(Out* o, GError* err) {
  char* name = g_dbus_error_is_remote_error(err) ? g_dbus_error_get_remote_error(err) : NULL;
  if (name) g_dbus_error_strip_remote_error(err);
  g_byte_array_set_size(o->b, 0); putU8(o, 'E'); putStr(o, name ? name : g_quark_to_string(err->domain)); putStr(o, err->message);
  g_free(name); g_error_free(err);
}
static void putBad(Out* o, const char* what) {
  g_byte_array_set_size(o->b, 0); putU8(o, 'E'); putStr(o, "org.freedesktop.DBus.Error.InvalidArgs"); putStr(o, what);
}

static int32_t sock = -1;
static void __attribute__((noreturn)) atEnd(void) { exit(0); }   // the broker ended

static void sendFrame(uint32_t id, uint32_t code, Out* o) {
  if (o->fds->len > MAX_FDS) {   // (no message of the desktop's has as many)
    for (guint k = 0; k < o->fds->len; k++) close(g_array_index(o->fds, int32_t, k));
    g_array_set_size(o->fds, 0);
    putBad(o, "ahl: too many descriptors");
  }
  const uint32_t head[4] = {o->b->len, id, code, o->fds->len};
  g_byte_array_prepend(o->b, (const uint8_t*) head, sizeof head);
  union { char buf[CMSG_SPACE(MAX_FDS * sizeof(int))]; struct cmsghdr align; } c = {0};
  for (gsize at = 0; at < o->b->len;) {
    struct iovec v = {o->b->data + at, o->b->len - at};
    struct msghdr h = {.msg_iov = &v, .msg_iovlen = 1};
    if (at == 0 && o->fds->len > 0) {
      h.msg_control = c.buf; h.msg_controllen = CMSG_SPACE(o->fds->len * sizeof(int));
      struct cmsghdr* p = CMSG_FIRSTHDR(&h);
      p->cmsg_level = SOL_SOCKET; p->cmsg_type = SCM_RIGHTS; p->cmsg_len = CMSG_LEN(o->fds->len * sizeof(int));
      memcpy(CMSG_DATA(p), o->fds->data, o->fds->len * sizeof(int));
    }
    ssize_t n = sendmsg(sock, &h, MSG_NOSIGNAL);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) atEnd();
    at += (gsize) n;
  }
  for (guint k = 0; k < o->fds->len; k++) close(g_array_index(o->fds, int32_t, k));
  g_byte_array_unref(o->b); g_array_unref(o->fds);
}
static void emitOut(uint32_t code, Out* o) { sendFrame(0, code, o); }
static Out newOut(void) { Out o = {g_byte_array_new(), g_array_new(FALSE, FALSE, sizeof(int32_t))}; return o; }

// connections and registrations by the broker's numbers, calls to exported objects not answered yet by the helper's own
typedef struct { int32_t conn; uint32_t code; GArray* regs; } Reg;   // code: the operation that made it; regs: guint, GDBus' numbers
static GHashTable *conns, *regs, *calls;
static int32_t lastCall;
static int64_t callNumber(int32_t n) { return ((int64_t) getpid() << 32) | n; }   // (an answer to a helper before this one is none of this one's)

static void unregister(GDBusConnection* d, Reg* r) {
  for (guint k = 0; k < r->regs->len; k++) {
    const guint n = g_array_index(r->regs, guint, k);
    if (r->code == SUBSCRIBE) g_dbus_connection_signal_unsubscribe(d, n);
    else if (r->code == WATCH) g_bus_unwatch_name(n);
    else if (r->code == EXPORT) g_dbus_connection_unregister_object(d, n);
    else g_dbus_connection_unregister_subtree(d, n);
  }
}
static void freeReg(gpointer p) { g_array_unref(((Reg*) p)->regs); g_free(p); }
static Reg* newReg(int32_t conn, uint32_t code, int32_t id) {
  Reg* r = g_new0(Reg, 1);
  r->conn = conn; r->code = code; r->regs = g_array_new(FALSE, FALSE, sizeof(guint));
  g_hash_table_replace(regs, GINT_TO_POINTER(id), r);
  return r;
}

static void signalCb(GDBusConnection* d, const char* sender, const char* path, const char* itf, const char* name, GVariant* p, gpointer id) {
  Out o = newOut();
  putI32(&o, GPOINTER_TO_INT(id)); putStr(&o, path); putStr(&o, itf); putStr(&o, name); fromBus(&o, p, NULL);
  emitOut(ON_SIGNAL, &o);
}
static void nameCb(int32_t id, gboolean present) { Out o = newOut(); putI32(&o, id); putU8(&o, present ? 1 : 0); emitOut(ON_NAME, &o); }
static void appeared(GDBusConnection* d, const char* name, const char* owner, gpointer id) { nameCb(GPOINTER_TO_INT(id), TRUE); }
static void vanished(GDBusConnection* d, const char* name, gpointer id) { nameCb(GPOINTER_TO_INT(id), FALSE); }
static void methodCb(GDBusConnection* d, const char* sender, const char* path, const char* itf, const char* m, GVariant* p, GDBusMethodInvocation* inv, gpointer id) {
  Out o = newOut();
  g_hash_table_insert(calls, GINT_TO_POINTER(++lastCall), inv);
  putI32(&o, GPOINTER_TO_INT(id)); putI64(&o, callNumber(lastCall)); putStr(&o, path); putStr(&o, itf); putStr(&o, m);
  fromBus(&o, p, g_dbus_message_get_unix_fd_list(g_dbus_method_invocation_get_message(inv)));
  emitOut(ON_CALL, &o);
}
static const GDBusInterfaceVTable VT = {methodCb, NULL, NULL, {0}};

typedef struct { int32_t id; GDBusNodeInfo* n; } Subtree;
static gchar** subEnumerate(GDBusConnection* d, const char* sender, const char* path, gpointer p) { return g_new0(gchar*, 1); }
static GDBusInterfaceInfo** subIntrospect(GDBusConnection* d, const char* sender, const char* path, const char* node, gpointer p) {
  GDBusInterfaceInfo** in = ((Subtree*) p)->n->interfaces;
  guint k = 0;
  while (in && in[k]) k++;
  GDBusInterfaceInfo** r = g_new0(GDBusInterfaceInfo*, k + 1);
  for (guint i = 0; i < k; i++) r[i] = g_dbus_interface_info_ref(in[i]);
  return r;
}
static const GDBusInterfaceVTable* subDispatch(GDBusConnection* d, const char* sender, const char* path, const char* itf, const char* node,
    gpointer* out, gpointer p) {
  *out = GINT_TO_POINTER(((Subtree*) p)->id);
  return &VT;
}
static const GDBusSubtreeVTable SVT = {subEnumerate, subIntrospect, subDispatch, {0}};
static void subFree(gpointer p) { g_dbus_node_info_unref(((Subtree*) p)->n); g_free(p); }

typedef struct { uint32_t id; int32_t conn; } Asked;
static Asked* asked(uint32_t id, int32_t conn) { Asked* a = g_new(Asked, 1); a->id = id; a->conn = conn; return a; }

static void connected(GObject* src, GAsyncResult* res, gpointer p) {
  Asked* a = p;
  GError* err = NULL;
  Out o = newOut();
  putU8(&o, 'R');
  GDBusConnection* d = g_dbus_connection_new_for_address_finish(res, &err);
  if (d) g_hash_table_replace(conns, GINT_TO_POINTER(a->conn), d); else putErr(&o, err);
  sendFrame(a->id, ANSWER, &o);
  g_free(a);
}

static void answered(GObject* src, GAsyncResult* res, gpointer p) {
  Asked* a = p;
  GError* err = NULL;
  GUnixFDList* fds = NULL;
  Out o = newOut();
  putU8(&o, 'R');
  GVariant* r = g_dbus_connection_call_with_unix_fd_list_finish(G_DBUS_CONNECTION(src), &fds, res, &err);
  if (r) { fromBus(&o, r, fds); g_variant_unref(r); } else putErr(&o, err);
  g_clear_object(&fds);
  sendFrame(a->id, ANSWER, &o);
  g_free(a);
}

static void exportXml(Out* o, GDBusConnection* d, int32_t id, const char* path, const char* xml, Reg* reg) {
  GError* err = NULL;
  GDBusNodeInfo* n = g_dbus_node_info_new_for_xml(xml, &err);
  guint r = 0;
  if (n && reg->code == EXPORT_SUBTREE) {
    Subtree* s = g_new0(Subtree, 1); s->id = id; s->n = n; n = NULL;
    r = g_dbus_connection_register_subtree(d, path, &SVT, G_DBUS_SUBTREE_FLAGS_DISPATCH_TO_UNENUMERATED_NODES, s, subFree, &err);
    if (r) g_array_append_val(reg->regs, r);
  } else for (GDBusInterfaceInfo** i = n ? n->interfaces : NULL; i && *i && !err; i++)
    if ((r = g_dbus_connection_register_object(d, path, *i, &VT, GINT_TO_POINTER(id), NULL, &err))) g_array_append_val(reg->regs, r);
  if (n) g_dbus_node_info_unref(n);
  if (err) { unregister(d, reg); g_array_set_size(reg->regs, 0); putErr(o, err); }
}

static void closeConnection(int32_t conn, GDBusConnection* d) {
  GHashTableIter i;
  gpointer r;
  g_hash_table_iter_init(&i, regs);
  while (g_hash_table_iter_next(&i, NULL, &r)) if (((Reg*) r)->conn == conn) { unregister(d, r); g_hash_table_iter_remove(&i); }
  g_dbus_connection_close_sync(d, NULL, NULL);
  g_hash_table_remove(conns, GINT_TO_POINTER(conn));
}

/** One operation of ahl.Dbus; the descriptors in belong to the caller. */
static void operation(uint32_t id, uint32_t code, const uint8_t* p, uint32_t n, const int32_t* fds, uint32_t nfds) {
  In in = {p, n, 0, fds, nfds, FALSE};
  Out o = newOut();
  putU8(&o, 'R');
  if (code == REPLY || code == ERROR) {
    const int64_t call = getI64(&in);
    const gpointer key = GINT_TO_POINTER((int32_t) call);
    GDBusMethodInvocation* inv = call == callNumber((int32_t) call) ? g_hash_table_lookup(calls, key) : NULL;
    char *a = getStr(&in), *b = code == ERROR ? getStr(&in) : NULL;
    if (inv) g_hash_table_remove(calls, key);
    if (!inv) putBad(&o, "ahl: no such call");
    else if (code == ERROR) g_dbus_method_invocation_return_dbus_error(inv, a ? a : "org.freedesktop.DBus.Error.Failed", b ? b : "");
    else {
      GUnixFDList* l = g_unix_fd_list_new();
      GVariant* v = params(&in, a, l);
      if (v) g_dbus_method_invocation_return_value_with_unix_fd_list(inv, v, l);
      else g_dbus_method_invocation_return_dbus_error(inv, "org.freedesktop.DBus.Error.Failed", "ahl: reply does not fit its type");
      g_object_unref(l);
    }
    g_free(a); g_free(b);
    sendFrame(id, ANSWER, &o);
    return;
  }
  const int32_t conn = (int32_t) getI64(&in);
  if (code == CONNECT) {
    const uint8_t kind = getU8(&in);
    GError* err = NULL;
    char* a = kind == 2 ? getStr(&in) : g_dbus_address_get_for_bus_sync(kind ? G_BUS_TYPE_SYSTEM : G_BUS_TYPE_SESSION, NULL, &err);
    if (a) {
      g_dbus_connection_new_for_address(a, G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
          NULL, NULL, connected, asked(id, conn));
      g_free(a); g_byte_array_unref(o.b); g_array_unref(o.fds);
      return;
    }
    if (err) putErr(&o, err); else putBad(&o, "ahl: no bus address");
    sendFrame(id, ANSWER, &o);
    return;
  }
  GDBusConnection* d = g_hash_table_lookup(conns, GINT_TO_POINTER(conn));
  if (!d) {
    putBad(&o, "ahl: no such connection");
    sendFrame(id, ANSWER, &o);
    return;
  }
  switch (code) {
    case CLOSE: closeConnection(conn, d); break;
    case CALL: case EMIT: {
      char *dest = code == CALL ? getStr(&in) : NULL, *path = getStr(&in), *itf = getStr(&in), *m = getStr(&in), *sig = getStr(&in);
      GUnixFDList* l = g_unix_fd_list_new();
      GVariant* a = params(&in, sig, l);
      const int32_t timeout = code == CALL ? getI32(&in) : 0;
      gboolean later = FALSE;
      if (!a || in.bad) { if (a) g_variant_unref(g_variant_ref_sink(a)); putBad(&o, "ahl: arguments do not fit their type"); }
      else if (code == EMIT) g_dbus_connection_emit_signal(d, NULL, path, itf, m, a, NULL);
      else {
        g_dbus_connection_call_with_unix_fd_list(d, dest, path, itf, m, a, NULL, G_DBUS_CALL_FLAGS_ALLOW_INTERACTIVE_AUTHORIZATION,
            timeout, l, NULL, answered, asked(id, conn));
        later = TRUE;
      }
      g_object_unref(l);
      g_free(dest); g_free(path); g_free(itf); g_free(m); g_free(sig);
      if (later) { g_byte_array_unref(o.b); g_array_unref(o.fds); return; }
      break;
    }
    case SUBSCRIBE: {
      const int32_t reg = getI32(&in);
      char *sender = getStr(&in), *path = getStr(&in), *itf = getStr(&in), *m = getStr(&in);
      const guint r = g_dbus_connection_signal_subscribe(d, sender, itf, m, path, NULL, G_DBUS_SIGNAL_FLAGS_NONE, signalCb, GINT_TO_POINTER(reg), NULL);
      g_array_append_val(newReg(conn, code, reg)->regs, r);
      g_free(sender); g_free(path); g_free(itf); g_free(m);
      break;
    }
    case WATCH: {
      const int32_t reg = getI32(&in);
      char* name = getStr(&in);
      const uint8_t start = getU8(&in);
      if (name && g_dbus_is_name(name)) {
        const guint r = g_bus_watch_name_on_connection(d, name, start ? G_BUS_NAME_WATCHER_FLAGS_AUTO_START : G_BUS_NAME_WATCHER_FLAGS_NONE,
            appeared, vanished, GINT_TO_POINTER(reg), NULL);
        g_array_append_val(newReg(conn, code, reg)->regs, r);
      } else putBad(&o, "ahl: not a name");
      g_free(name);
      break;
    }
    case EXPORT: case EXPORT_SUBTREE: {
      const int32_t reg = getI32(&in);
      char *path = getStr(&in), *xml = getStr(&in);
      if (path && xml && g_variant_is_object_path(path)) exportXml(&o, d, reg, path, xml, newReg(conn, code, reg)); else putBad(&o, "ahl: no path or interface");
      g_free(path); g_free(xml);
      break;
    }
    case UNSUBSCRIBE: case UNEXPORT: case UNEXPORT_SUBTREE: {
      const gpointer reg = GINT_TO_POINTER(getI32(&in));
      Reg* r = g_hash_table_lookup(regs, reg);
      if (r && r->conn == conn) { unregister(d, r); g_hash_table_remove(regs, reg); }
      break;
    }
    case UNIQUE_NAME: putStr(&o, g_dbus_connection_get_unique_name(d)); break;
    default: putBad(&o, "ahl: no such operation");
  }
  sendFrame(id, ANSWER, &o);
}

// n bytes, with the descriptors that come with them in fds (its number in *nfds)
static void take_bytes(uint8_t* p, gsize n, int32_t* fds, uint32_t* nfds) {
  for (gsize at = 0; at < n;) {
    union { char buf[CMSG_SPACE(MAX_FDS * sizeof(int))]; struct cmsghdr align; } c;
    struct iovec v = {p + at, n - at};
    struct msghdr h = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = c.buf, .msg_controllen = sizeof c.buf};
    ssize_t r = recvmsg(sock, &h, MSG_CMSG_CLOEXEC);
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) atEnd();
    for (struct cmsghdr* m = CMSG_FIRSTHDR(&h); m; m = CMSG_NXTHDR(&h, m)) {
      if (m->cmsg_level != SOL_SOCKET || m->cmsg_type != SCM_RIGHTS) continue;
      const uint32_t k = (uint32_t) ((m->cmsg_len - CMSG_LEN(0)) / sizeof(int));
      for (uint32_t i = 0; i < k; i++) {
        int fd;
        memcpy(&fd, CMSG_DATA(m) + i * sizeof fd, sizeof fd);
        if (fds && *nfds < MAX_FDS) fds[(*nfds)++] = fd; else close(fd);
      }
    }
    at += (gsize) r;
  }
}

static gboolean onSocket(gint fd, GIOCondition cond, gpointer d) {
  uint32_t head[4], nfds = 0;
  int32_t fds[MAX_FDS];
  take_bytes((uint8_t*) head, sizeof head, fds, &nfds);
  if (head[0] > MAX_BODY || head[3] != nfds) { fprintf(stderr, "ahl_desktop: a broken frame\n"); exit(1); }
  uint8_t* body = g_malloc(head[0] + 1);
  take_bytes(body, head[0], NULL, NULL);
  operation(head[1], head[2], body, head[0], fds, nfds);
  g_free(body);
  for (uint32_t i = 0; i < nfds; i++) close(fds[i]);
  return G_SOURCE_CONTINUE;
}

int main(int argc, char** argv) {
  struct sockaddr_un a = {.sun_family = AF_UNIX};
  if (argc != 2 || strlen(argv[1]) >= sizeof a.sun_path) { fprintf(stderr, "usage: ahl_desktop SOCKET\n"); return 2; }
  strcpy(a.sun_path, argv[1]);
  sock = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (sock < 0 || connect(sock, (struct sockaddr*) &a, sizeof a) != 0) { perror("ahl_desktop: the broker's socket"); return 1; }
  conns = g_hash_table_new_full(NULL, NULL, NULL, g_object_unref);
  regs = g_hash_table_new_full(NULL, NULL, NULL, freeReg);
  calls = g_hash_table_new(NULL, NULL);
  g_unix_fd_add(sock, G_IO_IN | G_IO_HUP | G_IO_ERR, onSocket, NULL);
  g_main_loop_run(g_main_loop_new(NULL, FALSE));
}
