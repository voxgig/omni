/* Omni internal JSON utilities: clone, path lookup, deep equality, and
 * the pattern subset: its gate and the engine that matches a pattern.
 *
 * Self-contained by design: the omni runner must be able to test *any*
 * library, including libraries that provide these same operations.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "omni.h"

omni_json *omni_clone(omni_pool *pool, const omni_json *val) {
  size_t index;

  if (NULL == val) {
    return NULL;
  }

  switch (val->type) {
    case OMNI_ABSENT:
      return omni_absent(pool);
    case OMNI_NULL:
      return omni_null(pool);
    case OMNI_BOOL:
      return omni_bool(pool, val->boolval);
    case OMNI_NUM:
      return omni_num(pool, val->numval);
    case OMNI_STR:
      return omni_str(pool, val->strval);
    case OMNI_LIST: {
      omni_json *out = omni_list(pool);
      for (index = 0; index < val->listlen; index++) {
        omni_list_push(out, omni_clone(pool, val->list[index]));
      }
      return out;
    }
    case OMNI_MAP: {
      omni_json *out = omni_map(pool);
      for (index = 0; index < val->maplen; index++) {
        omni_map_set(out, val->keys[index], omni_clone(pool, val->vals[index]));
      }
      return out;
    }
    default:
      return omni_absent(pool);
  }
}

/* Read a value by path. Returns an absent value when a step is missing. */
omni_json *omni_getpath(const omni_json *val, char **path, size_t pathlen) {
  const omni_json *current = val;
  size_t step;

  for (step = 0; step < pathlen; step++) {
    const char *part = path[step];

    if (omni_islist(current)) {
      char *end = NULL;
      long index = strtol(part, &end, 10);
      if (NULL == end || '\0' != *end || 0 > index || (size_t)index >= current->listlen) {
        return NULL;
      }
      current = current->list[index];
      continue;
    }

    if (omni_ismap(current)) {
      if (!omni_map_has(current, part)) {
        return NULL;
      }
      current = omni_map_get(current, part);
      continue;
    }

    return NULL;
  }

  return (omni_json *)current;
}

int omni_deepequal(const omni_json *a, const omni_json *b) {
  size_t index;

  if (a == b) {
    return 1;
  }

  if (NULL == a || NULL == b) {
    return omni_isabsent(a) && omni_isabsent(b);
  }

  if (a->type != b->type) {
    return 0;
  }

  switch (a->type) {
    case OMNI_ABSENT:
    case OMNI_NULL:
      return 1;
    case OMNI_BOOL:
      return (0 != a->boolval) == (0 != b->boolval);
    case OMNI_NUM:
      return a->numval == b->numval || (a->numval != a->numval && b->numval != b->numval);
    case OMNI_STR:
      return 0 == strcmp(a->strval, b->strval);
    case OMNI_LIST:
      if (a->listlen != b->listlen) {
        return 0;
      }
      for (index = 0; index < a->listlen; index++) {
        if (!omni_deepequal(a->list[index], b->list[index])) {
          return 0;
        }
      }
      return 1;
    case OMNI_MAP:
      if (a->maplen != b->maplen) {
        return 0;
      }
      for (index = 0; index < a->maplen; index++) {
        if (!omni_map_has(b, a->keys[index])) {
          return 0;
        }
        if (!omni_deepequal(a->vals[index], omni_map_get(b, a->keys[index]))) {
          return 0;
        }
      }
      return 1;
    default:
      return 0;
  }
}

#define OMNI_WALKMAX 64

static omni_json *omni_walkdown(omni_pool *pool, const omni_json *val, omni_apply apply,
                                void *data, char **path, size_t pathlen) {
  omni_json *next;
  size_t index;
  char part[32];

  if (omni_islist(val)) {
    next = omni_list(pool);
    for (index = 0; index < val->listlen; index++) {
      if (pathlen < OMNI_WALKMAX) {
        snprintf(part, sizeof(part), "%lu", (unsigned long)index);
        path[pathlen] = omni_pool_strdup(pool, part);
      }
      omni_list_push(next,
                     omni_walkdown(pool, val->list[index], apply, data, path, pathlen + 1));
    }
  } else if (omni_ismap(val)) {
    next = omni_map(pool);
    for (index = 0; index < val->maplen; index++) {
      if (pathlen < OMNI_WALKMAX) {
        path[pathlen] = val->keys[index];
      }
      omni_map_set(next, val->keys[index],
                   omni_walkdown(pool, val->vals[index], apply, data, path, pathlen + 1));
    }
  } else {
    next = omni_clone(pool, val);
  }

  return apply(data, pool, next, path, pathlen);
}

omni_json *omni_walk(omni_pool *pool, const omni_json *val, omni_apply apply, void *data) {
  char *path[OMNI_WALKMAX + 2];
  return omni_walkdown(pool, val, apply, data, path, 0);
}

omni_json *omni_nullmodifier(void *data, omni_pool *pool, const omni_json *val, char **path,
                             size_t pathlen) {
  const char *text = omni_strval(val);

  (void)data;
  (void)path;
  (void)pathlen;

  if (NULL == text) {
    return (omni_json *)val;
  }

  if (0 == strcmp(text, OMNI_NULLMARK)) {
    return omni_null(pool);
  }

  /* Replace every embedded NULLMARK with the word `null`. */
  {
    const char *mark = OMNI_NULLMARK;
    size_t marklen = strlen(mark);
    const char *at = strstr(text, mark);
    char *out;
    size_t outlen;
    const char *scan;
    char *write;

    if (NULL == at) {
      return (omni_json *)val;
    }

    outlen = strlen(text) + 1;
    out = (char *)omni_pool_alloc(pool, outlen);
    if (NULL == out) {
      return (omni_json *)val;
    }

    scan = text;
    write = out;
    while (NULL != (at = strstr(scan, mark))) {
      memcpy(write, scan, (size_t)(at - scan));
      write += (at - scan);
      memcpy(write, "null", 4);
      write += 4;
      scan = at + marklen;
    }
    strcpy(write, scan);

    return omni_str(pool, out);
  }
}

char *omni_pathify(omni_pool *pool, char **path, size_t pathlen) {
  size_t total = 1;
  size_t step;
  char *out;

  for (step = 0; step < pathlen; step++) {
    total += strlen(path[step]) + 1;
  }

  out = (char *)omni_pool_alloc(pool, total);
  if (NULL == out) {
    return NULL;
  }
  out[0] = '\0';

  for (step = 0; step < pathlen; step++) {
    if (0 < step) {
      strcat(out, ".");
    }
    strcat(out, path[step]);
  }

  return out;
}

/* ---- the pattern subset --------------------------------------------- */

/* A source and a text are read by UTF-16 unit, as a RegExp with no flag
 * reads them. DOCS.md gives the grammar. */

#define PAT_MAXCOUNT 1000
#define PAT_MAXDEPTH 50
#define PAT_NONE ((size_t)-1)

typedef unsigned short pat_unit;

typedef struct {
  pat_unit lo;
  pat_unit hi;
} pat_range;

/* Every reader's list of ranges starts with these, at these places. */
static const pat_range PAT_SETS[] = {
    {0x30, 0x39},
    {0x30, 0x39},     {0x41, 0x5a},     {0x5f, 0x5f},     {0x61, 0x7a},
    {0x09, 0x0d},     {0x20, 0x20},     {0xa0, 0xa0},     {0x1680, 0x1680}, {0x2000, 0x200a},
    {0x2028, 0x2029}, {0x202f, 0x202f}, {0x205f, 0x205f}, {0x3000, 0x3000}, {0xfeff, 0xfeff},
    {0x0a, 0x0a},     {0x0d, 0x0d},     {0x2028, 0x2029},
};
#define PAT_NSETS (sizeof(PAT_SETS) / sizeof(PAT_SETS[0]))
#define PAT_DIGIT 0
#define PAT_NDIGIT 1
#define PAT_WORD 1
#define PAT_NWORD 4
#define PAT_SPACE 5
#define PAT_NSPACE 10
#define PAT_LINEEND 15
#define PAT_NLINEEND 3

typedef enum {
  PAT_CHAR,
  PAT_CLASS,
  PAT_START,
  PAT_END,
  PAT_BOUNDARY,
  PAT_GROUP,
  PAT_SEQ,
  PAT_ALT,
  PAT_REPEAT
} pat_kind;

/* A node of the tree. Its children are a chain: `kid`, then each one's `next`. */
typedef struct {
  pat_kind kind;
  pat_unit unit;
  int negated;
  size_t from; /* a class: where its ranges start, and how many */
  size_t count;
  size_t min; /* a repeat; max is PAT_NONE where it has no upper end */
  size_t max;
  size_t kid;
  size_t next;
} pat_node;

typedef struct {
  pat_unit *src;
  size_t len;
  size_t pos;
  size_t depth;

  pat_node *nodes;
  size_t nnodes;
  size_t capnodes;
  pat_range *ranges;
  size_t nranges;
  size_t capranges;

  const char *what; /* why the source is outside the subset */
  char named[64];
  size_t at;
  int nomem;
} pat_reader;

/* A text held as bytes, read by UTF-16 unit under the WHATWG decoder's rule:
 * an ill-formed run is one U+FFFD, and the byte that ended it is read again.
 * No text gives more units than it has bytes. */
static pat_unit *pat_units(const char *text, size_t *count) {
  const unsigned char *bytes = (const unsigned char *)text;
  size_t len = strlen(text);
  pat_unit *out = (pat_unit *)malloc(sizeof(pat_unit) * (len + 1));
  size_t at = 0;
  size_t made = 0;

  if (NULL == out) {
    return NULL;
  }

  while (at < len) {
    unsigned int lead = bytes[at++];
    unsigned int low = 0x80;
    unsigned int high = 0xbf;
    unsigned long point;
    int more;

    if (lead < 0x80) {
      out[made++] = (pat_unit)lead;
      continue;
    }
    if (0xc2 <= lead && lead <= 0xdf) {
      more = 1;
      point = lead & 0x1f;
    } else if (0xe0 <= lead && lead <= 0xef) {
      more = 2;
      point = lead & 0x0f;
      low = 0xe0 == lead ? 0xa0 : low;
      high = 0xed == lead ? 0x9f : high;
    } else if (0xf0 <= lead && lead <= 0xf4) {
      more = 3;
      point = lead & 0x07;
      low = 0xf0 == lead ? 0x90 : low;
      high = 0xf4 == lead ? 0x8f : high;
    } else {
      out[made++] = 0xfffd;
      continue;
    }

    /* The terminator is a byte that cannot follow, so no read passes it. */
    for (; 0 < more; more--) {
      unsigned int next = bytes[at];
      if (next < low || high < next) {
        break;
      }
      point = (point << 6) | (next & 0x3f);
      low = 0x80;
      high = 0xbf;
      at++;
    }

    if (0 < more) {
      out[made++] = 0xfffd;
    } else if (point < 0x10000UL) {
      out[made++] = (pat_unit)point;
    } else {
      out[made++] = (pat_unit)(0xd800 + ((point - 0x10000UL) >> 10));
      out[made++] = (pat_unit)(0xdc00 + ((point - 0x10000UL) & 0x3ff));
    }
  }

  *count = made;
  return out;
}

static int pat_ishigh(unsigned int unit) { return 0xd800 <= unit && unit <= 0xdbff; }
static int pat_islow(unsigned int unit) { return 0xdc00 <= unit && unit <= 0xdfff; }

static size_t pat_refuse(pat_reader *rd, const char *what, size_t at) {
  rd->what = what;
  rd->at = at;
  return PAT_NONE;
}

/* Room for one more entry of a list, or 1 and the reader is out of memory. */
static int pat_room(pat_reader *rd, void **list, size_t entrysize, size_t used, size_t *cap) {
  size_t newcap = 0 == *cap ? 32 : *cap * 2;
  void *grown;

  if (used < *cap) {
    return 0;
  }
  if (newcap < *cap || ((size_t)-1) / entrysize < newcap) {
    rd->nomem = 1;
    return 1;
  }
  grown = realloc(*list, entrysize * newcap);
  if (NULL == grown) {
    rd->nomem = 1;
    return 1;
  }
  *list = grown;
  *cap = newcap;
  return 0;
}

static size_t pat_node_new(pat_reader *rd, pat_kind kind) {
  void *list = rd->nodes;
  pat_node *node;

  if (0 != pat_room(rd, &list, sizeof(pat_node), rd->nnodes, &rd->capnodes)) {
    return PAT_NONE;
  }
  rd->nodes = (pat_node *)list;

  node = &rd->nodes[rd->nnodes];
  memset(node, 0, sizeof(pat_node));
  node->kind = kind;
  node->kid = PAT_NONE;
  node->next = PAT_NONE;

  return rd->nnodes++;
}

static int pat_range_add(pat_reader *rd, unsigned int lo, unsigned int hi) {
  void *list = rd->ranges;

  if (0 != pat_room(rd, &list, sizeof(pat_range), rd->nranges, &rd->capranges)) {
    return 1;
  }
  rd->ranges = (pat_range *)list;

  rd->ranges[rd->nranges].lo = (pat_unit)lo;
  rd->ranges[rd->nranges].hi = (pat_unit)hi;
  rd->nranges++;
  return 0;
}

static int pat_is(const pat_reader *rd, char want, size_t offset) {
  return rd->pos + offset < rd->len && (unsigned int)want == rd->src[rd->pos + offset];
}

static int pat_isany(const pat_reader *rd, const char *wants) {
  for (; '\0' != *wants; wants++) {
    if (pat_is(rd, *wants, 0)) {
      return 1;
    }
  }
  return 0;
}

static int pat_among(unsigned int unit, const char *letters) {
  return 0 < unit && unit < 0x80 && NULL != strchr(letters, (int)unit);
}

/* The value of `count` hex digits at `at`, read digit by digit, or -1. */
static long pat_hexval(const pat_reader *rd, size_t at, size_t count) {
  long val = 0;
  size_t step;

  for (step = 0; step < count; step++) {
    unsigned int ch = at + step < rd->len ? rd->src[at + step] : 0;
    if (0x30 <= ch && ch <= 0x39) {
      val = val * 16 + (long)(ch - 0x30);
    } else if (0x41 <= ch && ch <= 0x46) {
      val = val * 16 + (long)(ch - 0x37);
    } else if (0x61 <= ch && ch <= 0x66) {
      val = val * 16 + (long)(ch - 0x57);
    } else {
      return -1;
    }
  }

  return val;
}

/* "the escape \X", with X written whole: a character past the BMP is both
 * of its units. */
static void pat_name_escape(pat_reader *rd) {
  unsigned long point = rd->src[rd->pos];
  unsigned int low = rd->pos + 1 < rd->len ? rd->src[rd->pos + 1] : 0;
  char utf8[5];
  size_t len = 0;

  if (pat_ishigh((unsigned int)point) && pat_islow(low)) {
    point = 0x10000UL + ((point - 0xd800) << 10) + (low - 0xdc00);
  } else if (pat_ishigh((unsigned int)point) || pat_islow((unsigned int)point)) {
    point = 0xfffd;
  }

  if (point < 0x80) {
    utf8[len++] = (char)point;
  } else if (point < 0x800) {
    utf8[len++] = (char)(0xc0 | (point >> 6));
    utf8[len++] = (char)(0x80 | (point & 0x3f));
  } else if (point < 0x10000UL) {
    utf8[len++] = (char)(0xe0 | (point >> 12));
    utf8[len++] = (char)(0x80 | ((point >> 6) & 0x3f));
    utf8[len++] = (char)(0x80 | (point & 0x3f));
  } else {
    utf8[len++] = (char)(0xf0 | (point >> 18));
    utf8[len++] = (char)(0x80 | ((point >> 12) & 0x3f));
    utf8[len++] = (char)(0x80 | ((point >> 6) & 0x3f));
    utf8[len++] = (char)(0x80 | (point & 0x3f));
  }
  utf8[len] = '\0';

  snprintf(rd->named, sizeof(rd->named), "the escape \\%s", utf8);
}

#define PAT_SET (-1L)
#define PAT_REFUSED (-2L)

/* The unit an escape stands for. PAT_SET for a set or a boundary, which is
 * left unread; PAT_REFUSED for one outside the subset. */
static long pat_escaped(pat_reader *rd, int inclass) {
  size_t at = rd->pos - 1;
  unsigned int ch;
  long val;

  if (rd->len <= rd->pos) {
    pat_refuse(rd, "a backslash at the end", at);
    return PAT_REFUSED;
  }
  ch = rd->src[rd->pos];

  if (pat_among(ch, "tnvfr")) {
    rd->pos++;
    return 't' == ch ? 0x09 : 'n' == ch ? 0x0a : 'v' == ch ? 0x0b : 'f' == ch ? 0x0c : 0x0d;
  }

  if ('x' == ch) {
    val = pat_hexval(rd, rd->pos + 1, 2);
    if (0 > val) {
      pat_refuse(rd, "\\x without two hex digits", at);
      return PAT_REFUSED;
    }
    rd->pos += 3;
    return val;
  }

  if ('u' == ch) {
    val = pat_hexval(rd, rd->pos + 1, 4);
    if (0 > val) {
      pat_refuse(rd, "\\u without four hex digits", at);
      return PAT_REFUSED;
    }
    if (0xd800 <= val && val <= 0xdfff) {
      pat_refuse(rd, "half of a character past the BMP", at);
      return PAT_REFUSED;
    }
    rd->pos += 5;
    return val;
  }

  if (pat_among(ch, "^$\\.*+?()[]{}|/") || (inclass && '-' == ch)) {
    rd->pos++;
    return (long)ch;
  }
  if (pat_among(ch, "dDwWsS") || (!inclass && pat_among(ch, "bB"))) {
    return PAT_SET;
  }
  if (inclass && 'b' == ch) {
    rd->pos++;
    return 0x08;
  }

  pat_name_escape(rd);
  pat_refuse(rd, rd->named, at);
  return PAT_REFUSED;
}

/* Where the set an escape names starts in the list of ranges, and its length. */
static size_t pat_setof(unsigned int name, size_t *count) {
  if ('d' == name || 'D' == name) {
    *count = PAT_NDIGIT;
    return PAT_DIGIT;
  }
  if ('w' == name || 'W' == name) {
    *count = PAT_NWORD;
    return PAT_WORD;
  }
  *count = PAT_NSPACE;
  return PAT_SPACE;
}

/* One member of a class: its unit, or PAT_SET after adding the ranges of the
 * set it names, or PAT_REFUSED. */
static long pat_member(pat_reader *rd, size_t open) {
  size_t at = rd->pos;
  unsigned int ch;
  long unit;
  size_t from;
  size_t count;
  size_t index;
  unsigned long gap = 0;

  if (rd->len <= rd->pos) {
    pat_refuse(rd, "a class that does not end", open);
    return PAT_REFUSED;
  }
  ch = rd->src[rd->pos];
  if ('[' == ch) {
    pat_refuse(rd, "a [ in a class (write \\[)", at);
    return PAT_REFUSED;
  }
  if (pat_ishigh(ch)) {
    pat_refuse(rd, "a character past the BMP in a class", at);
    return PAT_REFUSED;
  }
  rd->pos++;
  if ('\\' != ch) {
    return (long)ch;
  }

  unit = pat_escaped(rd, 1);
  if (PAT_SET != unit) {
    return unit;
  }

  ch = rd->src[rd->pos];
  rd->pos++;
  from = pat_setof(ch, &count);
  for (index = 0; index < count; index++) {
    const pat_range *range = &PAT_SETS[from + index];
    if ('d' == ch || 'w' == ch || 's' == ch) {
      if (0 != pat_range_add(rd, range->lo, range->hi)) {
        return PAT_REFUSED;
      }
      continue;
    }
    /* The other letter of the pair names what the set leaves out. */
    if (gap < range->lo && 0 != pat_range_add(rd, (unsigned int)gap, range->lo - 1U)) {
      return PAT_REFUSED;
    }
    gap = (unsigned long)range->hi + 1;
  }
  if (!('d' == ch || 'w' == ch || 's' == ch) && gap <= 0xffff &&
      0 != pat_range_add(rd, (unsigned int)gap, 0xffff)) {
    return PAT_REFUSED;
  }

  return PAT_SET;
}

static size_t pat_class(pat_reader *rd) {
  size_t open = rd->pos;
  size_t from = rd->nranges;
  size_t node;
  int negated;
  int first = 1;

  rd->pos++;
  negated = pat_is(rd, '^', 0);
  if (negated) {
    rd->pos++;
  }
  if (pat_is(rd, ']', 0)) {
    return pat_refuse(rd, "a class with no member, or with ] as its first", open);
  }

  while (!pat_is(rd, ']', 0)) {
    size_t at = rd->pos;
    size_t toat;
    long lo;
    long hi;

    if (rd->len <= rd->pos) {
      return pat_refuse(rd, "a class that does not end", open);
    }
    if (pat_is(rd, '-', 0)) {
      if (!first && !pat_is(rd, ']', 1)) {
        return pat_refuse(
            rd, "a hyphen in a class that is neither first, last nor between two characters",
            rd->pos);
      }
      rd->pos++;
      if (0 != pat_range_add(rd, 0x2d, 0x2d)) {
        return PAT_NONE;
      }
      first = 0;
      continue;
    }
    first = 0;

    lo = pat_member(rd, open);
    if (PAT_REFUSED == lo) {
      return PAT_NONE;
    }
    if (!pat_is(rd, '-', 0) || pat_is(rd, ']', 1)) {
      if (PAT_SET != lo && 0 != pat_range_add(rd, (unsigned int)lo, (unsigned int)lo)) {
        return PAT_NONE;
      }
      continue;
    }

    if (PAT_SET == lo) {
      return pat_refuse(rd, "a range from a class escape", at);
    }
    rd->pos++;
    if (rd->len <= rd->pos) {
      return pat_refuse(rd, "a class that does not end", open);
    }
    if (pat_is(rd, '-', 0)) {
      return pat_refuse(rd, "a range to an unescaped hyphen", rd->pos);
    }
    toat = rd->pos;
    hi = pat_member(rd, open);
    if (PAT_REFUSED == hi) {
      return PAT_NONE;
    }
    if (PAT_SET == hi) {
      return pat_refuse(rd, "a range to a class escape", toat);
    }
    if (hi < lo) {
      return pat_refuse(rd, "a range out of order", at);
    }
    if (0 != pat_range_add(rd, (unsigned int)lo, (unsigned int)hi)) {
      return PAT_NONE;
    }
    if (pat_is(rd, '-', 0) && !pat_is(rd, ']', 1)) {
      return pat_refuse(rd, "a hyphen after a range", rd->pos);
    }
  }
  rd->pos++;

  node = pat_node_new(rd, PAT_CLASS);
  if (PAT_NONE != node) {
    rd->nodes[node].negated = negated;
    rd->nodes[node].from = from;
    rd->nodes[node].count = rd->nranges - from;
  }
  return node;
}

/* The number at *scan, read digit by digit and refused past its fourth
 * digit. -1 where no digit stands, -2 when refused. */
static long pat_number(pat_reader *rd, size_t *scan, size_t at) {
  long val = 0;
  int digits = 0;

  while (*scan < rd->len && 0x30 <= rd->src[*scan] && rd->src[*scan] <= 0x39) {
    digits++;
    if (4 < digits) {
      snprintf(rd->named, sizeof(rd->named), "a count past %d", PAT_MAXCOUNT);
      pat_refuse(rd, rd->named, at);
      return -2;
    }
    val = val * 10 + (long)(rd->src[*scan] - 0x30);
    (*scan)++;
  }

  return 0 == digits ? -1 : val;
}

/* A count at a `{`. 1 when it is refused. */
static int pat_count(pat_reader *rd, size_t *min, size_t *max) {
  static const char *const nocount = "a { that opens no count (write \\{)";
  size_t at = rd->pos;
  size_t scan = rd->pos + 1;
  long low = pat_number(rd, &scan, at);
  long high = low;

  if (-2 == low) {
    return 1;
  }
  if (0 > low) {
    pat_refuse(rd, nocount, at);
    return 1;
  }

  if (scan < rd->len && ',' == rd->src[scan]) {
    scan++;
    if (scan < rd->len && '}' == rd->src[scan]) {
      high = -1;
    } else {
      high = pat_number(rd, &scan, at);
      if (-2 == high) {
        return 1;
      }
      if (0 > high) {
        pat_refuse(rd, nocount, at);
        return 1;
      }
    }
  }
  if (!(scan < rd->len && '}' == rd->src[scan])) {
    pat_refuse(rd, nocount, at);
    return 1;
  }
  if (0 <= high && high < low) {
    pat_refuse(rd, "a count out of order", at);
    return 1;
  }
  if (PAT_MAXCOUNT < low || PAT_MAXCOUNT < high) {
    snprintf(rd->named, sizeof(rd->named), "a count past %d", PAT_MAXCOUNT);
    pat_refuse(rd, rd->named, at);
    return 1;
  }
  rd->pos = scan + 1;

  *min = (size_t)low;
  *max = 0 > high ? PAT_NONE : (size_t)high;
  return 0;
}

static size_t pat_alt(pat_reader *rd);

static size_t pat_atom(pat_reader *rd) {
  size_t at = rd->pos;
  unsigned int unit = at < rd->len ? rd->src[at] : 0;
  size_t node;
  size_t inner;
  long escaped;

  if (rd->len <= at) {
    return pat_node_new(rd, PAT_SEQ);
  }

  if ('(' == unit) {
    rd->pos++;
    if (pat_is(rd, '?', 0)) {
      if (!pat_is(rd, ':', 1)) {
        return pat_refuse(rd, "a group that opens with (? and is not (?:", at);
      }
      rd->pos += 2;
    }
    rd->depth++;
    if (PAT_MAXDEPTH < rd->depth) {
      snprintf(rd->named, sizeof(rd->named), "groups nested past %d", PAT_MAXDEPTH);
      return pat_refuse(rd, rd->named, at);
    }
    inner = pat_alt(rd);
    if (PAT_NONE == inner) {
      return PAT_NONE;
    }
    rd->depth--;
    if (!pat_is(rd, ')', 0)) {
      return pat_refuse(rd, "a group that does not close", at);
    }
    rd->pos++;
    node = pat_node_new(rd, PAT_GROUP);
    if (PAT_NONE != node) {
      rd->nodes[node].kid = inner;
    }
    return node;
  }

  if ('[' == unit) {
    return pat_class(rd);
  }

  if ('.' == unit) {
    rd->pos++;
    node = pat_node_new(rd, PAT_CLASS);
    if (PAT_NONE != node) {
      rd->nodes[node].negated = 1;
      rd->nodes[node].from = PAT_LINEEND;
      rd->nodes[node].count = PAT_NLINEEND;
    }
    return node;
  }

  if ('^' == unit || '$' == unit) {
    rd->pos++;
    return pat_node_new(rd, '^' == unit ? PAT_START : PAT_END);
  }

  if ('\\' == unit) {
    rd->pos++;
    escaped = pat_escaped(rd, 0);
    if (PAT_REFUSED == escaped) {
      return PAT_NONE;
    }
    if (PAT_SET != escaped) {
      node = pat_node_new(rd, PAT_CHAR);
      if (PAT_NONE != node) {
        rd->nodes[node].unit = (pat_unit)escaped;
      }
      return node;
    }

    unit = rd->src[rd->pos];
    rd->pos++;
    if ('b' == unit || 'B' == unit) {
      node = pat_node_new(rd, PAT_BOUNDARY);
      if (PAT_NONE != node) {
        rd->nodes[node].negated = 'B' == unit;
      }
      return node;
    }
    node = pat_node_new(rd, PAT_CLASS);
    if (PAT_NONE != node) {
      rd->nodes[node].negated = 'D' == unit || 'W' == unit || 'S' == unit;
      rd->nodes[node].from = pat_setof(unit, &rd->nodes[node].count);
    }
    return node;
  }

  if ('*' == unit || '+' == unit || '?' == unit) {
    return pat_refuse(rd, "a quantifier with nothing to repeat", at);
  }
  if ('{' == unit) {
    return pat_refuse(rd, "a { with nothing to repeat (write \\{)", at);
  }
  if ('}' == unit) {
    return pat_refuse(rd, "a } that closes nothing (write it with a backslash)", at);
  }
  if (']' == unit) {
    return pat_refuse(rd, "a ] that closes nothing (write it with a backslash)", at);
  }

  rd->pos++;
  node = pat_node_new(rd, PAT_CHAR);
  if (PAT_NONE == node) {
    return PAT_NONE;
  }
  rd->nodes[node].unit = (pat_unit)unit;
  if (!pat_ishigh(unit) || rd->len <= rd->pos) {
    return node;
  }

  /* Both units of a character past the BMP, in order. A quantifier here
   * would repeat the second alone. */
  inner = pat_node_new(rd, PAT_CHAR);
  if (PAT_NONE == inner) {
    return PAT_NONE;
  }
  rd->nodes[inner].unit = rd->src[rd->pos];
  rd->pos++;
  if (pat_isany(rd, "*+?{")) {
    return pat_refuse(rd, "a quantifier on a character past the BMP (group it)", rd->pos);
  }
  rd->nodes[node].next = inner;
  inner = node;
  node = pat_node_new(rd, PAT_SEQ);
  if (PAT_NONE != node) {
    rd->nodes[node].kid = inner;
  }
  return node;
}

static size_t pat_term(pat_reader *rd) {
  size_t atom = pat_atom(rd);
  size_t at = rd->pos;
  size_t min = 0;
  size_t max = PAT_NONE;
  size_t node;
  pat_kind kind;

  if (PAT_NONE == atom) {
    return PAT_NONE;
  }

  if (pat_is(rd, '*', 0)) {
    rd->pos++;
  } else if (pat_is(rd, '+', 0)) {
    rd->pos++;
    min = 1;
  } else if (pat_is(rd, '?', 0)) {
    rd->pos++;
    max = 1;
  } else if (pat_is(rd, '{', 0)) {
    if (0 != pat_count(rd, &min, &max)) {
      return PAT_NONE;
    }
  } else {
    return atom;
  }

  kind = rd->nodes[atom].kind;
  if (PAT_START == kind || PAT_END == kind || PAT_BOUNDARY == kind) {
    return pat_refuse(rd, "a quantifier on an assertion", at);
  }
  if (pat_is(rd, '?', 0)) {
    return pat_refuse(rd, "a lazy quantifier (the greedy one matches the same texts)", rd->pos);
  }
  if (pat_isany(rd, "*+{")) {
    return pat_refuse(rd, "a quantifier on a quantifier", rd->pos);
  }

  node = pat_node_new(rd, PAT_REPEAT);
  if (PAT_NONE != node) {
    rd->nodes[node].kid = atom;
    rd->nodes[node].min = min;
    rd->nodes[node].max = max;
  }
  return node;
}

static size_t pat_seq(pat_reader *rd) {
  size_t seq = pat_node_new(rd, PAT_SEQ);
  size_t last = PAT_NONE;

  if (PAT_NONE == seq) {
    return PAT_NONE;
  }

  while (rd->pos < rd->len && !pat_isany(rd, "|)")) {
    size_t term = pat_term(rd);
    if (PAT_NONE == term) {
      return PAT_NONE;
    }
    if (PAT_NONE == last) {
      rd->nodes[seq].kid = term;
    } else {
      rd->nodes[last].next = term;
    }
    last = term;
  }

  return seq;
}

static size_t pat_alt(pat_reader *rd) {
  size_t first = pat_seq(rd);
  size_t last = first;
  size_t alt;

  if (PAT_NONE == first || !pat_is(rd, '|', 0)) {
    return first;
  }

  alt = pat_node_new(rd, PAT_ALT);
  if (PAT_NONE == alt) {
    return PAT_NONE;
  }
  rd->nodes[alt].kid = first;

  while (pat_is(rd, '|', 0)) {
    size_t branch;
    rd->pos++;
    branch = pat_seq(rd);
    if (PAT_NONE == branch) {
      return PAT_NONE;
    }
    rd->nodes[last].next = branch;
    last = branch;
  }

  return alt;
}

/* Counts multiply through nesting, and the product has a ceiling of its own.
 * 1 when it is passed. */
static int pat_weigh(pat_reader *rd, size_t node, size_t room) {
  size_t kid;

  if (PAT_REPEAT == rd->nodes[node].kind) {
    size_t most = PAT_NONE == rd->nodes[node].max ? rd->nodes[node].min : rd->nodes[node].max;
    if (room < most) {
      snprintf(rd->named, sizeof(rd->named), "counts that multiply past %d", PAT_MAXCOUNT);
      pat_refuse(rd, rd->named, 0);
      return 1;
    }
    room = 0 < most ? room / most : room;
  }

  for (kid = rd->nodes[node].kid; PAT_NONE != kid; kid = rd->nodes[kid].next) {
    if (0 != pat_weigh(rd, kid, room)) {
      return 1;
    }
  }
  return 0;
}

/* Take a source as units. 1 when there is no memory for it. */
static int pat_open(pat_reader *rd, const char *source) {
  size_t index;

  memset(rd, 0, sizeof(pat_reader));
  rd->src = pat_units(source, &rd->len);
  if (NULL == rd->src) {
    return 1;
  }
  for (index = 0; index < PAT_NSETS; index++) {
    if (0 != pat_range_add(rd, PAT_SETS[index].lo, PAT_SETS[index].hi)) {
      return 1;
    }
  }
  return 0;
}

static void pat_close(pat_reader *rd) {
  free(rd->src);
  free(rd->nodes);
  free(rd->ranges);
}

/* The gate: the root of the tree of a source in the subset, or PAT_NONE with
 * `what` and `at` saying why it is outside. */
static size_t pat_parse(pat_reader *rd) {
  size_t root;

  if (0 == rd->len) {
    return pat_refuse(rd, "an empty pattern", 0);
  }

  root = pat_alt(rd);
  if (PAT_NONE == root) {
    return PAT_NONE;
  }
  if (rd->pos < rd->len) {
    return pat_refuse(rd, "a ) that closes nothing", rd->pos);
  }
  if (0 != pat_weigh(rd, root, PAT_MAXCOUNT)) {
    return PAT_NONE;
  }

  return root;
}

const char *omni_checkpattern(omni_pool *pool, const char *source) {
  static const char *const form = "pattern outside the subset: %s at %lu: /%s/";
  pat_reader rd;
  char *said = NULL;

  if (NULL == source) {
    source = "";
  }

  if (0 == pat_open(&rd, source) && PAT_NONE == pat_parse(&rd) && !rd.nomem) {
    size_t size = strlen(form) + strlen(rd.what) + strlen(source) + 32;
    said = (char *)omni_pool_alloc(pool, size);
    if (NULL != said) {
      snprintf(said, size, form, rd.what, (unsigned long)rd.at, source);
    }
  }
  pat_close(&rd);

  return said;
}

typedef enum {
  PAT_OP_CHAR,
  PAT_OP_CLASS,
  PAT_OP_SPLIT,
  PAT_OP_JUMP,
  PAT_OP_START,
  PAT_OP_END,
  PAT_OP_BOUNDARY,
  PAT_OP_MATCH
} pat_op;

/* One step of a compiled pattern. A class holds its ranges in x and y, as
 * where they start and how many; a split holds both ways on, a jump one. */
typedef struct {
  unsigned char op;
  unsigned char negated;
  pat_unit unit;
  size_t x;
  size_t y;
} pat_step;

typedef struct {
  const pat_reader *rd;
  pat_step *steps;
  size_t nsteps;
  size_t cap;
  int nomem;
} pat_prog;

/* Write one step and answer where it stands. Out of memory, the step is
 * dropped and the program is marked. */
static size_t pat_emit(pat_prog *prog, pat_op op, size_t x, size_t y) {
  pat_step *step;

  if (prog->nomem) {
    return 0;
  }
  if (prog->nsteps == prog->cap) {
    size_t newcap = 0 == prog->cap ? 64 : prog->cap * 2;
    pat_step *grown = NULL;
    if (prog->cap < newcap && newcap <= ((size_t)-1) / sizeof(pat_step)) {
      grown = (pat_step *)realloc(prog->steps, sizeof(pat_step) * newcap);
    }
    if (NULL == grown) {
      prog->nomem = 1;
      return 0;
    }
    prog->steps = grown;
    prog->cap = newcap;
  }

  step = &prog->steps[prog->nsteps];
  step->op = (unsigned char)op;
  step->negated = 0;
  step->unit = 0;
  step->x = x;
  step->y = y;

  return prog->nsteps++;
}

/* The tree as steps. A count is written out: its least turns in a row, then
 * each further turn behind a split, or one loop where it has no upper end. */
static void pat_build(pat_prog *prog, size_t at) {
  const pat_node *node = &prog->rd->nodes[at];
  size_t kid;
  size_t turn;
  size_t split;
  size_t chain = PAT_NONE;
  size_t step;

  if (prog->nomem) {
    return;
  }

  switch (node->kind) {
    case PAT_CHAR:
      step = pat_emit(prog, PAT_OP_CHAR, 0, 0);
      if (!prog->nomem) {
        prog->steps[step].unit = node->unit;
      }
      return;
    case PAT_CLASS:
      step = pat_emit(prog, PAT_OP_CLASS, node->from, node->count);
      if (!prog->nomem) {
        prog->steps[step].negated = (unsigned char)(0 != node->negated);
      }
      return;
    case PAT_START:
      pat_emit(prog, PAT_OP_START, 0, 0);
      return;
    case PAT_END:
      pat_emit(prog, PAT_OP_END, 0, 0);
      return;
    case PAT_BOUNDARY:
      step = pat_emit(prog, PAT_OP_BOUNDARY, 0, 0);
      if (!prog->nomem) {
        prog->steps[step].negated = (unsigned char)(0 != node->negated);
      }
      return;
    case PAT_GROUP:
    case PAT_SEQ:
      for (kid = node->kid; PAT_NONE != kid; kid = prog->rd->nodes[kid].next) {
        pat_build(prog, kid);
      }
      return;
    case PAT_ALT:
      /* Each branch but the last ends in a jump past the rest. Until the
       * end is known, a jump holds the place of the jump before it. */
      for (kid = node->kid; PAT_NONE != kid; kid = prog->rd->nodes[kid].next) {
        if (PAT_NONE == prog->rd->nodes[kid].next) {
          pat_build(prog, kid);
          break;
        }
        split = pat_emit(prog, PAT_OP_SPLIT, prog->nsteps + 1, 0);
        pat_build(prog, kid);
        chain = pat_emit(prog, PAT_OP_JUMP, chain, 0);
        if (prog->nomem) {
          return;
        }
        prog->steps[split].y = prog->nsteps;
      }
      while (PAT_NONE != chain && !prog->nomem) {
        step = prog->steps[chain].x;
        prog->steps[chain].x = prog->nsteps;
        chain = step;
      }
      return;
    case PAT_REPEAT:
      for (turn = 0; turn < node->min; turn++) {
        pat_build(prog, node->kid);
      }
      if (PAT_NONE == node->max) {
        split = pat_emit(prog, PAT_OP_SPLIT, prog->nsteps + 1, 0);
        pat_build(prog, node->kid);
        pat_emit(prog, PAT_OP_JUMP, split, 0);
        if (!prog->nomem) {
          prog->steps[split].y = prog->nsteps;
        }
        return;
      }
      /* A split holds the place of the split before it until the end is known. */
      for (turn = node->min; turn < node->max; turn++) {
        chain = pat_emit(prog, PAT_OP_SPLIT, prog->nsteps + 1, chain);
        pat_build(prog, node->kid);
      }
      while (PAT_NONE != chain && !prog->nomem) {
        step = prog->steps[chain].y;
        prog->steps[chain].y = prog->nsteps;
        chain = step;
      }
      return;
  }
}

static int pat_inranges(const pat_range *ranges, size_t count, unsigned int unit) {
  size_t index;
  for (index = 0; index < count; index++) {
    if (ranges[index].lo <= unit && unit <= ranges[index].hi) {
      return 1;
    }
  }
  return 0;
}

/* One pass over a text: the steps alive at a position, each visited once. */
typedef struct {
  const pat_prog *prog;
  const pat_unit *text;
  size_t len;
  size_t *mark;
  size_t *stack;
} pat_run;

static int pat_isword(const pat_run *run, size_t at) {
  return at < run->len && pat_inranges(&PAT_SETS[PAT_WORD], PAT_NWORD, run->text[at]);
}

/* Add a step at a position, following the steps that take no unit. 1 when
 * the pattern is found. */
static int pat_add(pat_run *run, size_t *list, size_t *nlist, size_t first, size_t pos) {
  size_t depth = 0;
  int found = 0;

  run->stack[depth++] = first;
  while (0 < depth) {
    size_t pc = run->stack[--depth];
    const pat_step *step = &run->prog->steps[pc];
    int before;

    if (pos == run->mark[pc]) {
      continue;
    }
    run->mark[pc] = pos;

    switch (step->op) {
      case PAT_OP_JUMP:
        run->stack[depth++] = step->x;
        break;
      case PAT_OP_SPLIT:
        run->stack[depth++] = step->y;
        run->stack[depth++] = step->x;
        break;
      case PAT_OP_START:
        if (0 == pos) {
          run->stack[depth++] = pc + 1;
        }
        break;
      case PAT_OP_END:
        if (run->len == pos) {
          run->stack[depth++] = pc + 1;
        }
        break;
      case PAT_OP_BOUNDARY:
        before = 0 < pos && pat_isword(run, pos - 1);
        if ((before != pat_isword(run, pos)) != (0 != step->negated)) {
          run->stack[depth++] = pc + 1;
        }
        break;
      case PAT_OP_MATCH:
        found = 1;
        break;
      default:
        list[(*nlist)++] = pc;
    }
  }

  return found;
}

/* Is the program's pattern found anywhere in the text? The lists are sized
 * by the program: a step is marked once a position, and adds at most two. */
static int pat_find(const pat_prog *prog, const pat_unit *text, size_t len) {
  size_t nsteps = prog->nsteps;
  size_t *room = NULL;
  size_t *live;
  size_t *next;
  size_t nlive = 0;
  size_t nnext = 0;
  size_t pos;
  size_t index;
  int found = 0;
  pat_run run;

  if (nsteps <= ((size_t)-1) / sizeof(size_t) / 5 - 1) {
    room = (size_t *)malloc(sizeof(size_t) * (5 * nsteps + 2));
  }
  if (NULL == room) {
    return 0;
  }

  run.prog = prog;
  run.text = text;
  run.len = len;
  run.mark = room;
  run.stack = room + nsteps;
  live = room + 3 * nsteps + 2;
  next = live + nsteps;
  for (index = 0; index < nsteps; index++) {
    run.mark[index] = PAT_NONE;
  }

  for (pos = 0; pos <= len; pos++) {
    size_t *swap;

    found = pat_add(&run, live, &nlive, 0, pos);
    if (found || pos == len) {
      break;
    }

    /* A step added for the next position is marked with it, so one mark
     * serves both lists. */
    nnext = 0;
    for (index = 0; index < nlive && !found; index++) {
      const pat_step *step = &prog->steps[live[index]];
      int takes = PAT_OP_CHAR == step->op
                      ? text[pos] == step->unit
                      : pat_inranges(prog->rd->ranges + step->x, step->y, text[pos]) !=
                            (0 != step->negated);
      if (takes) {
        found = pat_add(&run, next, &nnext, live[index] + 1, pos + 1);
      }
    }
    if (found) {
      break;
    }

    swap = live;
    live = next;
    next = swap;
    nlive = nnext;
  }

  free(room);
  return found;
}

int omni_regex_find(const char *pattern, const char *text) {
  pat_reader rd;
  pat_prog prog;
  pat_unit *units = NULL;
  size_t len = 0;
  size_t root;
  int found = 0;

  if (NULL == pattern || NULL == text) {
    return 0;
  }

  memset(&prog, 0, sizeof(pat_prog));
  prog.rd = &rd;

  root = 0 == pat_open(&rd, pattern) ? pat_parse(&rd) : PAT_NONE;
  if (PAT_NONE != root) {
    pat_build(&prog, root);
    pat_emit(&prog, PAT_OP_MATCH, 0, 0);
    units = prog.nomem ? NULL : pat_units(text, &len);
  }
  if (NULL != units) {
    found = pat_find(&prog, units, len);
  }

  free(units);
  free(prog.steps);
  pat_close(&rd);

  return found;
}
