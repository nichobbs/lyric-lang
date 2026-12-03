# Native: async results and tasks of by-value records and inline unions lower from TIR (D1043)

Docs/70 phase 4a (#8613). An `async func` returning a by-value record or inline union, and `spawn`/`await` of its task, lower from TIR: the result is boxed and handed to the task, and an await reads a copy back. Clears the `an async result of this type` and `a task of #N` census entries.
