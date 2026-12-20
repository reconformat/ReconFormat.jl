# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT

# Writes a scenario of recon-spec's read/write matrix (matrix/README.md), for tools/matrix.py:
#
#     julia --project=PATH/TO/ReconFormat.jl bin/recon-write.jl SCENARIO.msgpack OUT
#
# OUT is written as a wall if it ends in .wll, otherwise as a meld. Exit status: 0 written,
# 1 failed, 2 for wrong arguments.

using ReconFormat

exit(ReconFormat.write_main(ARGS))
