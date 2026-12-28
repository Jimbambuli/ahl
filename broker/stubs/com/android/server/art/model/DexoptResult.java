package com.android.server.art.model;

/** Compile-only: see ArtManagerLocal. */
public abstract class DexoptResult {
    public static final int DEXOPT_PERFORMED = 20, DEXOPT_FAILED = 30, DEXOPT_CANCELLED = 40;
    public static final int EXTENDED_SKIPPED_STORAGE_LOW = 1;
    public int getFinalStatus() { throw new UnsupportedOperationException(); }
    public abstract java.util.List<PackageDexoptResult> getPackageDexoptResults();
    public static abstract class PackageDexoptResult {
        public abstract java.util.List<DexContainerFileDexoptResult> getDexContainerFileDexoptResults();
    }
    public static abstract class DexContainerFileDexoptResult {
        public abstract int getExtendedStatusFlags();
    }
}
