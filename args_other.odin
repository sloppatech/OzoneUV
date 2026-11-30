#+build !windows
package ozone

import "core:os"

// Elsewhere the command line is UTF-8 already.
utf8_args :: proc() -> []string { return os.args }
