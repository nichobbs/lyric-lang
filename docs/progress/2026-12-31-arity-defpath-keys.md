# Function keys are name and parameter count (#10497, D1678)

Overload keys no longer carry parameter types. A member parameter written `Self` is recorded in the interface (format 18). Keys of older interfaces are rewritten as they are read, so those libraries need no rebuild.
