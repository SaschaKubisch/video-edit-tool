import Testing

/// The real-time and the heavy tests, one at a time: a film that plays while others export
/// loses frames, and exports side by side crowd each other out. Each file of such tests
/// puts its suite in here; the suite keeps its name, so `--filter` finds it as before.
@Suite(.serialized) enum OneAtATime {}
