"""Checks of documents against the model in backend/core (issue #146).

Each check takes any value and returns a list of Problem(path, reason),
empty when the document fits the model. Bad data is a result here, never
an exception: a caller decides what to do with what was found.
"""
