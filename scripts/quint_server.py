"""Legacy TLC endpoint selection, retained for the endpoint regression test."""
import socket


def tlc_endpoint():
    """Choose a local ephemeral port to avoid the shared Quint default server."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        return "localhost:" + str(listener.getsockname()[1])
