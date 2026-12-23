"""The model of linux-setup (issue #146).

What a finding, a plan, a fix and a setting are, and the texts that show
them to a user, as plain data and pure functions: no file, process or
environment access (tests/python/test_dependency_rules.py). The scripts
produce the documents; backend/validation checks them against this model.
"""
