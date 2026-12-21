"""linux-setup backend package.

The modules historically use flat sibling imports (run as scripts from a
checkout). Make those work when imported as a package (installed entry
point) by putting this directory on sys.path (issue #110).
"""

import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
