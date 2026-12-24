/// A browser tab cannot end itself; the caller's exit flow simply stops here.
Never terminateProcessNow() =>
    throw UnsupportedError('A web page cannot exit the process');
