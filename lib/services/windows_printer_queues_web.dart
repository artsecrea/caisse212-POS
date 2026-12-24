/// No Windows spooler in a browser; callers fall back as if Windows refused.
Map<String, Object?> readWindowsPrinterQueues() =>
    throw UnsupportedError('No print spooler on web');
