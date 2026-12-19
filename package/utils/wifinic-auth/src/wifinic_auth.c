#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>

extern char *crypt(const char *, const char *);

#define SHADOW "/etc/shadow"
#define MAXLINE 1024

static int read_pw(char *buf, size_t sz) {
	if (!fgets(buf, (int)sz, stdin))
		return -1;
	size_t n = strlen(buf);
	while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r'))
		buf[--n] = 0;
	return (int)n;
}

static int find_line(FILE *f, const char *user, char *out, size_t osz) {
	char line[MAXLINE];
	size_t ul = strlen(user);
	while (fgets(line, sizeof(line), f)) {
		if (strncmp(line, user, ul) == 0 && line[ul] == ':') {
			size_t n = strlen(line);
			if (n > 0 && line[n - 1] == '\n')
				line[--n] = 0;
			snprintf(out, osz, "%s", line);
			return 0;
		}
	}
	return -1;
}

int main(int argc, char **argv) {
	if (argc < 3) {
		fprintf(stderr, "usage: wifinic-auth check|set <user>\n");
		return 2;
	}
	char pw[256];
	if (read_pw(pw, sizeof(pw)) < 0)
		return 2;

	if (strcmp(argv[1], "check") == 0) {
		FILE *f = fopen(SHADOW, "r");
		if (!f)
			return 2;
		char rec[MAXLINE];
		if (find_line(f, argv[2], rec, sizeof(rec)) != 0) {
			fclose(f);
			return 2;
		}
		fclose(f);
		char *p = strchr(rec, ':');
		if (!p)
			return 1;
		char *h = p + 1;
		char *e = strchr(h, ':');
		if (!e)
			return 1;
		*e = 0;
		if (!*h || h[0] == '!' || h[0] == '*')
			return 1;
		char *c = crypt(pw, h);
		if (!c)
			return 1;
		return strcmp(c, h) == 0 ? 0 : 1;
	} else if (strcmp(argv[1], "set") == 0) {
		if (pw[0] == 0)
			return 2;
		unsigned char rnd[8];
		int fd = open("/dev/urandom", O_RDONLY);
		if (fd < 0)
			return 2;
		if (read(fd, rnd, sizeof(rnd)) != (ssize_t)sizeof(rnd)) {
			close(fd);
			return 2;
		}
		close(fd);
		static const char b64[] = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
		char salt[32];
		int sl = 0;
		salt[sl++] = '$';
		salt[sl++] = '6';
		salt[sl++] = '$';
		for (int i = 0; i < 16; i++)
			salt[sl++] = b64[(rnd[i % 8] + i) & 63];
		salt[sl++] = '$';
		salt[sl] = 0;
		char *h = crypt(pw, salt);
		if (!h || strlen(h) >= MAXLINE)
			return 2;

		FILE *in = fopen(SHADOW, "r");
		if (!in)
			return 2;
		FILE *out = fopen(SHADOW ".tmp", "w");
		if (!out) {
			fclose(in);
			return 2;
		}
		if (fchmod(fileno(out), 0600) != 0) {
			fclose(in);
			fclose(out);
			unlink(SHADOW ".tmp");
			return 2;
		}
		char line[MAXLINE];
		int done = 0;
		size_t ul = strlen(argv[2]);
		while (fgets(line, sizeof(line), in)) {
			if (!done && strncmp(line, argv[2], ul) == 0 && line[ul] == ':') {
				char *hs = line + ul + 1;
				char *e = strchr(hs, ':');
				if (e) {
					fprintf(out, "%.*s%s%s", (int)(hs - line), line, h, e);
					done = 1;
					continue;
				}
			}
			fputs(line, out);
		}
		fclose(in);
		int werr = ferror(out);
		if (fclose(out) != 0)
			werr = 1;
		if (werr || !done) {
			unlink(SHADOW ".tmp");
			return 2;
		}
		if (rename(SHADOW ".tmp", SHADOW) != 0) {
			unlink(SHADOW ".tmp");
			return 2;
		}
		return 0;
	}
	return 2;
}
