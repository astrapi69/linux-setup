"""One thing a document gets wrong (issue #146)."""

from collections import namedtuple

# path: where in the document, e.g. "findings[3].severity";
# reason: what is wrong there, e.g. "is missing".
Problem = namedtuple("Problem", ["path", "reason"])

_KINDS = {
    str: "a string",
    int: "an integer",
    list: "a list",
    dict: "an object",
}


def type_problems(value, kind, path):
    """[] when value has the type kind, else the one problem. A bool is not
    an integer here, although Python's bool is an int."""
    if kind is int and isinstance(value, bool):
        return [Problem(path, f"is not {_KINDS[kind]}")]
    if isinstance(value, kind):
        return []
    return [Problem(path, f"is not {_KINDS[kind]}")]


def fields_problems(doc, required, optional, path):
    """Problems of the named fields of an object: a required field that is
    missing, and a field of the wrong type. Other fields are not checked."""
    problems = []
    for field, kind in required.items():
        if field not in doc:
            problems.append(Problem(f"{path}.{field}", "is missing"))
        else:
            problems.extend(type_problems(doc[field], kind, f"{path}.{field}"))
    for field, kind in optional.items():
        if field in doc:
            problems.extend(type_problems(doc[field], kind, f"{path}.{field}"))
    return problems


def non_empty_problems(doc, fields, path):
    """A string field that is empty; a missing or non-string one is already
    a problem of fields_problems."""
    return [Problem(f"{path}.{field}", "is empty")
            for field in fields
            if isinstance(doc.get(field), str) and not doc[field]]
