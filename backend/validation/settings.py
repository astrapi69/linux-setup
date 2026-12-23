"""Check of a setting's value against its schema (issues #88, #146).

The schemas are in backend/core/settings_schema.py. The reasons are the
messages the settings store raises and the daemon and the CLI pass on.
"""

from .problem import Problem


def setting_problems(key, value, schema):
    """[] when schema accepts value for key, else the one problem."""
    if key not in schema:
        return [Problem(key, f"Unknown setting: {key}")]
    rule = schema[key]
    t = rule["type"]
    if t == "bool":
        if not isinstance(value, bool):
            return [Problem(key, f"{key} must be a bool")]
    elif t == "int":
        if isinstance(value, bool) or not isinstance(value, int):
            return [Problem(key, f"{key} must be an int")]
        if "min" in rule and value < rule["min"]:
            return [Problem(key, f"{key} must be >= {rule['min']}")]
        if "max" in rule and value > rule["max"]:
            return [Problem(key, f"{key} must be <= {rule['max']}")]
    elif t == "str":
        if not isinstance(value, str):
            return [Problem(key, f"{key} must be a string")]
        if "choices" in rule and value not in rule["choices"]:
            return [Problem(key, f"{key} must be one of {rule['choices']}")]
    elif t == "list":
        if not isinstance(value, list) or not all(isinstance(x, str) for x in value):
            return [Problem(key, f"{key} must be a list of strings")]
    else:
        return [Problem(key, f"Unsupported schema type for {key}: {t}")]
    return []
