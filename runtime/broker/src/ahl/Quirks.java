package ahl;

/** The workarounds for faults of others (quirks/*.java, its README.md), each a class of the broker's as long as its file is there. */
final class Quirks {
    /** A new one of the class NAME, or what is there without it. */
    static <T> T of(String name, Class<T> as, T without) {
        try { return as.cast(Class.forName("ahl." + name).getDeclaredConstructor().newInstance()); }
        catch (ClassNotFoundException e) { return without; }
        catch (ReflectiveOperationException e) { throw new IllegalStateException(e); }
    }
}
