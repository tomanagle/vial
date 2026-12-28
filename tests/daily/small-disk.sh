# Start on a bounded, disposable disk. The offline metadata tests below
# require the 1 GiB ext4 template used by the guest pressure test.
LAB_SMALL_DISK=1
. "$(dirname "$0")/lab.sh"
