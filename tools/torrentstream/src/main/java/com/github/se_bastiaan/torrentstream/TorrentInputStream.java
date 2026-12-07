package com.github.se_bastiaan.torrentstream;

import org.libtorrent4j.AlertListener;
import org.libtorrent4j.alerts.Alert;
import org.libtorrent4j.alerts.AlertType;

import java.io.FilterInputStream;
import java.io.IOException;
import java.io.InputStream;

class TorrentInputStream extends FilterInputStream implements AlertListener {
    private Torrent torrent;
    private boolean stopped;
    private long location;

    TorrentInputStream(Torrent torrent, InputStream inputStream) {
        super(inputStream);

        this.torrent = torrent;
    }

    @Override
    protected void finalize() throws Throwable {
        synchronized (this) {
            stopped = true;
            notifyAll();
        }

        super.finalize();
    }

    private synchronized boolean waitForPiece(long offset) {
        while (!Thread.currentThread().isInterrupted() && !stopped) {
            try {
                // Update libtorrent priorities when ExoPlayer seeks or reads ahead.
                torrent.setInterestedBytes(offset);
                if (torrent.hasBytes(offset)) {
                    return true;
                }

                wait();
            } catch (InterruptedException ex) {
                Thread.currentThread().interrupt();
            }
        }

        return false;
    }

    @Override
    public synchronized int read() throws IOException {
        if (!waitForPiece(location)) {
            return -1;
        }

        location++;

        return super.read();
    }

    @Override
    public synchronized int read(byte[] buffer, int offset, int length) throws IOException {
        if (length == 0) {
            return 0;
        }

        int pieceLength = torrent.getTorrentHandle().torrentFile().pieceLength();
        if (pieceLength <= 0) {
            throw new IOException("Invalid torrent piece length.");
        }

        // Never read across a piece boundary before that next piece is ready.
        // ExoPlayer may request buffers starting at an arbitrary byte offset.
        if (!waitForPiece(location)) {
            return -1;
        }

        long bytesUntilNextPiece = pieceLength - (location % pieceLength);
        int safeLength = (int) Math.min(length, bytesUntilNextPiece);
        int count = super.read(buffer, offset, safeLength);
        if (count > 0) {
            location += count;
        }
        return count;
    }

    @Override
    public void close() throws IOException {
        synchronized (this) {
            stopped = true;
            notifyAll();
        }

        super.close();
    }

    @Override
    public synchronized long skip(long n) throws IOException {
        long skipped = super.skip(n);
        if (skipped > 0) {
            location += skipped;
            torrent.setInterestedBytes(location);
        }
        return skipped;
    }

    @Override
    public boolean markSupported() {
        return false;
    }

    private synchronized void pieceFinished() {
        notifyAll();
    }

    @Override
    public int[] types() {
        return new int[]{
                AlertType.PIECE_FINISHED.swig(),
        };
    }

    @Override
    public void alert(Alert<?> alert) {
        switch (alert.type()) {
            case PIECE_FINISHED:
                pieceFinished();
                break;
            default:
                break;
        }
    }
}