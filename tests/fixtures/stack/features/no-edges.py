from wstack_stack import stack


def alone_round_trip():
    """
    Given: one task in the queue
    When:  the service picks it up
    Then:  the task reaches done
    Edges: none
    Kind:  happy
    """
    stack.http("example-service", "GET", "/health")


def alone_with_a_note():
    """
    Given: one task in the queue
    When:  the service picks it up
    Then:  the task reaches done
    Edges: none (the service has no neighbor)
    Kind:  happy
    """
    stack.http("example-service", "GET", "/health")
