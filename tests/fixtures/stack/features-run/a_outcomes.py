from wstack_stack import stack


def passes():
    """
    Given: g
    When: w
    Then: t
    Edges: example-service -> worker-a
    Kind: happy
    """


def fails():
    """
    Given: g
    When: w
    Then: t
    Edges: example-service -> worker-a
    Kind: failure
    """
    assert False, "secret-value-123 is wrong\nsecond line"


def breaks():
    """
    Given: g
    When: w
    Then: t
    Edges: example-service -> worker-a
    Kind: failure
    """
    raise ValueError("boom")


def injects():
    """
    Given: g
    When: w
    Then: t
    Edges: example-service -> worker-a
    Kind: failure
    """
    stack.inject()


def exits():
    """
    Given: g
    When: w
    Then: t
    Edges: example-service -> worker-a
    Kind: failure
    """
    raise SystemExit(3)


def passes_after_inject():
    """
    Given: g
    When: w
    Then: t
    Edges: example-service -> worker-a
    Kind: happy
    """


def reaches_legacy():
    """
    Given: g
    When: w
    Then: t
    Edges: example-service -> legacy-d
    Kind: happy
    """
    raise RuntimeError("must not run")
