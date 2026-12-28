package ahl;

import java.lang.reflect.Field;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.NoSuchElementException;

/** ConnectivityService's BPF maps in memory: on a device bpfloader pins them in /sys/fs/bpf/net_shared and the kernel enforces them; here the maps live in this process and nothing is enforced by the kernel. */
final class BpfMapsInMemory {
    private BpfMapsInMemory() { }

    static void install(ClassLoader cl) throws ReflectiveOperationException {
        Class<?> netMaps = cl.loadClass("android.net.connectivity.com.android.server.BpfNetMaps");
        List<String> names = new ArrayList<>();
        for (Method m : netMaps.getMethods()) {
            String n = m.getName();
            if (!n.startsWith("set") || !n.endsWith("ForTest") || m.getParameterCount() != 1) continue;
            String name = n.substring(3, n.length() - "ForTest".length());
            Class<?> type = m.getParameterTypes()[0];
            if (type.isInterface() && name.endsWith("Map")) m.invoke(null, map(cl, type, name));
            else if (name.endsWith("BpfBoolean")) {   // a map of one value behind a class
                // (R8 left out its constructor for tests, which takes the map)
                Field unsafe = Class.forName("sun.misc.Unsafe").getDeclaredField("theUnsafe");
                unsafe.setAccessible(true);
                Object value = unsafe.getType().getMethod("allocateInstance", Class.class).invoke(unsafe.get(null), type);
                for (Field f : type.getDeclaredFields()) if (!Modifier.isStatic(f.getModifiers())) { f.setAccessible(true); f.set(value, map(cl, f.getType(), name)); }
                m.invoke(null, value);
            } else continue;
            names.add(name);
        }
        D.log("broker: net: BPF maps in memory: " + names);
    }

    private static Object map(ClassLoader cl, Class<?> type, String name) { return Proxy.newProxyInstance(cl, new Class<?>[] {type}, new InMemory(name)); }

    private static final class InMemory implements InvocationHandler {
        private final String name;
        private final LinkedHashMap<Object, Object> entries = new LinkedHashMap<>();

        InMemory(String name) { this.name = name; }

        @Override
        public Object invoke(Object proxy, Method method, Object[] args) throws Throwable {
            String op = method.getName();
            if (method.getDeclaringClass() == Object.class) {
                switch (op) {
                    case "equals": return proxy == args[0];
                    case "hashCode": return System.identityHashCode(proxy);
                    default: return "BpfMapsInMemory." + name;
                }
            }
            List<Object[]> snapshot;
            synchronized (entries) {
                switch (op) {
                    case "updateEntry": entries.put(args[0], args[1]); return null;
                    case "insertEntry":
                        if (entries.containsKey(args[0])) throw new IllegalStateException(args[0] + " already exists");
                        entries.put(args[0], args[1]);
                        return null;
                    case "replaceEntry":
                        if (!entries.containsKey(args[0])) throw new NoSuchElementException(args[0] + " not found");
                        entries.put(args[0], args[1]);
                        return null;
                    case "insertOrReplaceEntry": return entries.put(args[0], args[1]) == null;
                    case "deleteEntry": return entries.remove(args[0]) != null;
                    case "getFirstKey": return entries.isEmpty() ? null : entries.keySet().iterator().next();
                    case "getNextKey": {
                        boolean found = false;
                        for (Object k : entries.keySet()) {
                            if (found) return k;
                            if (k.equals(args[0])) found = true;
                        }
                        return found || entries.isEmpty() ? null : entries.keySet().iterator().next();
                    }
                    case "isEmpty": return entries.isEmpty();
                    case "containsKey": return entries.containsKey(args[0]);
                    case "getValue": return entries.get(args[0]);
                    case "clear": entries.clear(); return null;
                    case "close": return null;
                    case "forEach":
                        snapshot = new ArrayList<>();
                        for (Map.Entry<Object, Object> e : entries.entrySet()) snapshot.add(new Object[] {e.getKey(), e.getValue()});
                        break;
                    default: throw new UnsupportedOperationException("IBpfMap." + op);
                }
            }
            // forEach: the action runs outside the lock, on a snapshot (it may delete entries, as callers of BpfMap do)
            Method accept = method.getParameterTypes()[0].getMethod("accept", Object.class, Object.class);
            for (Object[] kv : snapshot) {
                try {
                    accept.invoke(args[0], kv[0], kv[1]);
                } catch (InvocationTargetException e) {
                    throw e.getCause();
                }
            }
            return null;
        }
    }
}
