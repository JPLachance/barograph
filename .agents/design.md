# Design first

Most review rounds come from a design problem that was found after the code was written. So,
before you code a change that adds state, write a short design note. State is a file, a field, a
limit, a process or something that one program gives to another.

## Write the note

1. **What must always be true.** Examples: each request is counted once; a retry never sends again
   what was accepted; the password is never in a command's arguments.
2. **Each new piece of state.** What occurs if it is missing, old, half-written, or written by two
   copies of the program?
3. **Each failure.** What occurs after a crash before, during and after each write, send, rename
   and stop of a process?
4. **Each limit,** and what occurs when it is reached.
5. **Values that look the same.** Swift's `is Bool` also accepts the JSON numbers 0 and 1.

## Choose, then test

- Choose the simplest design that keeps every rule. Use behavior that already has tests, such as
  the reader's restart or an existing file format, before you add new state.
- Write one test for each rule. Set the limits very low, and cause a failure at each step.
