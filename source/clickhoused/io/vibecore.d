/++
Moved to `dbwire.io.vibecore` (package dbwire) in 0.9; this module re-exports
it, so existing imports keep working. Compiled only when vibe-core is in the
application's dependency graph.

Internal: this module is not part of the stable API and may change in any
release.

Copyright: Copyright © 2026, Vadim Lopatin
License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0).
+/
module clickhoused.io.vibecore;

version (Have_vibe_core) public import dbwire.io.vibecore;
