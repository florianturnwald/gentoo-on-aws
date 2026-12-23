# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

inherit acct-user

DESCRIPTION="User for the Amazon CloudWatch agent"
ACCT_USER_ID=-1
ACCT_USER_GROUPS=( cwagent )

acct-user_add_deps
