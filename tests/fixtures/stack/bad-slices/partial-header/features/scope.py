from wstack_stack import stack


def missing_kind():
    """
    Given: one video folder
    When:  the client posts it
    Then:  the task reaches done
    Edges: example-service -> worker-a
    """
    stack.http("example-service", "POST", "/folders")
