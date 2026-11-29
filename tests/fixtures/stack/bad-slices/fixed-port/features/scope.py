from wstack_stack import stack


def round_trip_completes():
    """
    Given: one video folder in the storage substitute
    When:  the client posts it to /folders
    Then:  the task reaches done within 300 s
    Edges: example-service -> worker-a
    Kind:  happy
    """
    stack.http("example-service", "POST", "/folders")


def worker_rejects_bad_folder():
    """
    Given: a folder with no video files
    When:  the client posts it to /folders
    Then:  the task reaches failed
    Edges: example-service -> worker-a
    Kind:  failure
    """
    stack.http("example-service", "POST", "/folders")


def helper_without_header():
    return 1
