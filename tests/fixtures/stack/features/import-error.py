from wstack_module_that_does_not_exist import nothing


def never_runs():
    """
    Given: a module that does not exist
    When:  the file is imported
    Then:  the import fails
    Edges: example-service -> worker-a
    Kind:  failure
    """
    nothing()
