# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Prints a recon file's canonical JSON (recon-spec fixtures/README.md), for recon-spec's
# tools/check.py and the S3 read/write matrix:
#
#     julia --project=PATH/TO/ReconFormat.jl bin/recon-dump.jl FILE|URL
#
# Exit status: 0 on success, 1 if the file cannot be read, 2 for wrong arguments.

using ReconFormat

exit(ReconFormat.dump_main(ARGS))
