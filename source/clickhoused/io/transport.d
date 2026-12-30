/++
Moved to `dbwire.io.transport` (package dbwire) in 0.9; this module re-exports it, so
existing imports keep working.

Internal, except `Transport` and `TransportFactory`, which `import clickhoused;`
gives too: the rest of this module is not part of the stable API and may change
in any release.

Copyright: Copyright © 2026, Vadim Lopatin
License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0).
+/
module clickhoused.io.transport;

public import dbwire.io.transport;
