package exitpolicy

// Subset required by the original country check.
type Location struct{ IP, CountryCode string }
type State string

const (
	Passed  State = "passed"
	Failed  State = "failed"
	Unknown State = "unknown"
)
