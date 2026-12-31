"""Keep what an MLX model has already read, so a follow-up starts where the last message ended.

A model's memory of a chat is one entry per layer. Plain attention entries can be rewound to any
earlier length. Sliding windows and recurrent states can't, so the state is also copied at the
"mark": the end of the newest question, up to where the next request is sure to match.
"""
import copy

import mlx.core as mx


def shared(a, b):
    """How many leading tokens two lists have in common."""
    n = min(len(a),len(b))
    if a[:n]==b[:n]:
        return n
    return next(i for i in range(n) if a[i]!=b[i])


def handle(value):
    # In-place writes change the array object itself. A new object keeps the old contents.
    if isinstance(value,mx.array):
        return value[...]
    return type(value)(handle(v) for v in value) if type(value) in (list,tuple) else value


def clone(entry):
    new = copy.copy(entry)
    for name,value in vars(entry).items():
        setattr(new,name,handle(value))
    return new


def plain(entry):
    return type(entry).__name__ in ("KVCache","QuantizedKVCache")


class Recall:
    def __init__(self, make):
        self.make = make    # Returns an empty cache for the model
        self.key = None
        self.clear()

    def clear(self):
        self.cache,self.tokens,self.mark = None,[],None

    def start(self, tokens, key=None):
        """A cache holding as much of `tokens` as possible, and how many it holds. At least one is left to read."""
        if key!=self.key:
            self.clear()
            self.key = key
        n = min(shared(self.tokens,tokens),len(tokens)-1)
        extra = len(self.tokens)-n
        if self.cache and n and not extra:
            pass
        elif self.cache and n and all(c.is_trimmable() for c in self.cache):
            for c in self.cache:
                c.trim(extra)
        elif self.mark and self.mark[0]==tokens[:len(self.mark[0])] and len(self.mark[0])<len(tokens):
            n = len(self.mark[0])
            # Plain entries only ever grow past the mark, so rewinding them is enough.
            self.cache = [clone(kept) if kept else live for kept,live in zip(self.mark[1],self.cache or self.mark[1])]
            for c in self.cache:
                if plain(c):
                    c.trim(c.offset-n)
        else:
            self.clear()
            self.cache,n = self.make(),0
        self.tokens = tokens[:n]
        if self.mark and len(self.mark[0])>n:
            self.mark = None
        return self.cache,n

    def save(self, tokens, whole=False):
        """Remember this point. `whole` copies plain entries too, for engines that replace them while replying."""
        self.tokens = list(tokens)
        if whole or not all(plain(c) for c in self.cache):
            self.mark = (list(tokens),[None if plain(c) and not whole else clone(c) for c in self.cache])

    def finish(self, tokens):
        """Record what the cache holds after a reply. `tokens` is everything the model may have read."""
        lengths = {c.offset for c in self.cache or () if hasattr(c,"offset")}
        if len(lengths)==1 and 0<(n:=lengths.pop())<=len(tokens):
            self.tokens = list(tokens[:n])
        else:
            self.drop()

    def drop(self):
        """Forget the reply and keep the mark, if the mark can stand alone."""
        if self.mark and all(self.mark[1]):
            self.cache,self.tokens = None,[]
        else:
            self.clear()
