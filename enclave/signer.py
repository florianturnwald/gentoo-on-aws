# Runs in the enclave. Creates or opens the signing key and answers gpg over vsock, the private key never leaves it.
import base64, ctypes, fcntl, json, os, socket, struct, subprocess, threading

RUN = "/run/signer"                     # everything in the enclave is in memory
AGENT, CONTROL = 5000, 5001             # vsock ports
UID = "Gentoo on AWS binary packages"
b64, unb64 = lambda b: base64.b64encode(b).decode(), base64.b64decode
lock, used, ready = threading.Lock(), False, threading.Event()


def run(*cmd, data=None):
    return subprocess.run(cmd, input=data, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout


def gpg(*args, data=None):
    return run("gpg", "--batch", "--quiet", "--pinentry-mode", "loopback", *args, data=data)


def nsm(request):
    """Sends a CBOR request to the Nitro Secure Module."""
    out, size = ctypes.create_string_buffer(request, len(request)), 0x3000
    buf = ctypes.create_string_buffer(size)
    msg = bytearray(struct.pack("QQQQ", ctypes.addressof(out), len(request), ctypes.addressof(buf), size))
    with open("/dev/nsm", "r+b", buffering=0) as dev:
        fcntl.ioctl(dev, 0xC0200A00, msg)
    return buf.raw[:struct.unpack("QQQQ", msg)[3]]


def attest():
    """Attestation document with the public key KMS has to encrypt its answer for."""
    key = open(RUN + "/kms.der", "rb").read()
    text = lambda s: bytes([0x60 + len(s)]) + s.encode()
    data = lambda b: b"\x59" + struct.pack(">H", len(b)) + b
    answer = nsm(b"\xa1" + text("Attestation") + b"\xa3" + text("user_data") + b"\xf6" + text("nonce") + b"\xf6"
                 + text("public_key") + data(key))
    start = answer.index(text("document") + b"\x59") + 10
    return answer[start + 2:start + 2 + struct.unpack(">H", answer[start:start + 2])[0]]


def data_key(answer):
    """Decrypts CiphertextForRecipient, a CMS message, and keeps the data key as a passphrase."""
    plain = run("openssl", "cms", "-decrypt", "-binary", "-inform", "DER", "-inkey", RUN + "/kms.pem", data=unb64(answer))
    if len(plain) != 32:
        raise ValueError("no data key")
    with open(RUN + "/data-key", "w") as f:
        f.write(plain.hex())
    return ("--passphrase-file", RUN + "/data-key")


def control(request):
    global used
    if request["op"] == "attest":
        return {"document": b64(attest())}
    with lock:                          # one key and one attempt per start
        if used:
            return {"error": "this enclave has been used, start a new one"}
        used = True
    secret, sealed = data_key(request["key"]), None
    if request["op"] == "new":
        gpg("--passphrase", "", "--quick-generate-key", UID, "rsa4096", "sign", "never")
        sealed = gpg("--cipher-algo", "AES256", *secret, "--symmetric", data=gpg("--passphrase", "", "--export-secret-keys"))
    else:
        gpg("--import", data=gpg(*secret, "--decrypt", data=unb64(request["sealed"])))
    os.unlink(RUN + "/data-key")
    fpr = [x.split(":")[9] for x in gpg("--with-colons", "-K").decode().splitlines() if x.startswith("fpr")][0]
    ready.set()
    print("signer: key", fpr, flush=True)
    return {"fingerprint": fpr, "public": gpg("--armor", "--export", fpr).decode(), **({"sealed": b64(sealed)} if sealed else {})}


def on_control(conn):
    text = b""
    while part := conn.recv(65536):
        text += part
        if len(text) > 1 << 20:
            return
    try:
        answer = control(json.loads(text))
    except Exception as e:              # the cause stays in the enclave, it is only visible in debug mode
        print("signer:", repr(e), getattr(e, "stderr", b""), flush=True)
        answer = {"error": "refused"}
    conn.sendall(json.dumps(answer).encode())


def pump(a, b):
    try:
        while part := a.recv(65536):
            b.sendall(part)
    except OSError:
        pass
    for s in (a, b):
        try:
            s.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass


def on_agent(conn):
    """Connects gpg on the instance with the restricted socket of gpg-agent, which signs but does not export."""
    if not ready.is_set():
        return
    with socket.socket(socket.AF_UNIX) as agent:
        agent.connect(RUN + "/S.restricted")
        threading.Thread(target=pump, args=(agent, conn), daemon=True).start()
        pump(conn, agent)


def listen(port):
    s = socket.socket(socket.AF_VSOCK)
    s.bind((socket.VMADDR_CID_ANY, port))
    s.listen(16)
    return s


def serve(port, handler):
    def handle(conn):
        with conn:
            handler(conn)
    server = listen(port)
    while True:
        threading.Thread(target=handle, args=(server.accept()[0],), daemon=True).start()


def main():
    os.umask(0o077)
    os.mkdir(RUN)
    os.environ.update(GNUPGHOME=RUN, HOME=RUN, PATH="/usr/bin", LC_ALL="C.UTF-8")
    run("openssl", "genpkey", "-quiet", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", RUN + "/kms.pem")
    run("openssl", "pkey", "-in", RUN + "/kms.pem", "-pubout", "-outform", "DER", "-out", RUN + "/kms.der")
    subprocess.run(["gpg-agent", "--homedir", RUN, "--daemon", "--disable-scdaemon", "--extra-socket", RUN + "/S.restricted"],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    threading.Thread(target=serve, args=(AGENT, on_agent), daemon=True).start()
    print("signer: ready", flush=True)
    serve(CONTROL, on_control)


if __name__ == "__main__":
    main()
