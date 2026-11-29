"""Test stand-in for the Task 20 stack object."""


class _Stack:
    injected = False
    jobs = []

    def _start_scenario(self):
        self.injected = False

    def http(self, *args, **kwargs):
        return None

    def inject(self, *args, **kwargs):
        self.injected = True


stack = _Stack()
