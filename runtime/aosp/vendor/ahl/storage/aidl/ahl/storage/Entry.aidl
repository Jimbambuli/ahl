package ahl.storage;

import ahl.storage.Stat;

/** A directory's entry: its name, type (d_type) and attributes. */
parcelable Entry {
    String name;
    int type;
    Stat stat;
}
