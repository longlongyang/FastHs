; A nonempty cons has span zero. Arrays encode twice their signed length.
; An odd span identifies a forward prefix starting at the allocation base.
%fast.list = type { ptr, i64 }
%fast.array = type { i64, i64, i64 } ; used, capacity, allocating region depth
@fast_rt_region_depth = external global i64
declare ptr @fast_rt_list_grow(ptr, ptr, i64, i64)
declare void @fast_rt_list_reverse(ptr, ptr, i64)

define internal %fast.list @fh_list_tail(%fast.list %xs, i64 %stride, i64 %tailOffset) alwaysinline {
  %head = extractvalue %fast.list %xs, 0
  %span = extractvalue %fast.list %xs, 1
  %node = icmp eq i64 %span, 0
  br i1 %node, label %linked, label %packed
linked:
  %field = getelementptr inbounds i8, ptr %head, i64 %tailOffset
  %tail = load %fast.list, ptr %field
  ret %fast.list %tail
packed:
  %n = ashr i64 %span, 1
  %forward = icmp sgt i64 %n, 0
  %negStride = sub i64 0, %stride
  %step = select i1 %forward, i64 %stride, i64 %negStride
  %next = getelementptr i8, ptr %head, i64 %step
  %delta = select i1 %forward, i64 -1, i64 1
  %remaining = add i64 %n, %delta
  %done = icmp eq i64 %remaining, 0
  %base = select i1 %done, ptr null, ptr %next
  %encoded = shl i64 %remaining, 1
  %v = insertvalue %fast.list poison, ptr %base, 0
  %result = insertvalue %fast.list %v, i64 %encoded, 1
  ret %fast.list %result
}

; Only the unshared next slot of a prefix in the current region is writable.
define internal ptr @fh_list_snoc(ptr %out, ptr %input, i64 %stride, i64 %hint) alwaysinline {
  %xs = load %fast.list, ptr %input
  %base = extractvalue %fast.list %xs, 0
  %span = extractvalue %fast.list %xs, 1
  %prefix = trunc i64 %span to i1
  br i1 %prefix, label %array, label %grow
array:
  %end = lshr i64 %span, 1
  %header = getelementptr inbounds %fast.array, ptr %base, i64 -1
  %capaddr = getelementptr inbounds %fast.array, ptr %header, i32 0, i32 1
  %owneraddr = getelementptr inbounds %fast.array, ptr %header, i32 0, i32 2
  %used = load i64, ptr %header
  %cap = load i64, ptr %capaddr
  %owner = load i64, ptr %owneraddr
  %region = load i64, ptr @fast_rt_region_depth
  %frontier = icmp eq i64 %end, %used
  %space = icmp ult i64 %end, %cap
  %local = icmp eq i64 %owner, %region
  %room = and i1 %frontier, %space
  %extend = and i1 %room, %local
  br i1 %extend, label %append, label %grow
append:
  %next = add i64 %end, 1
  store i64 %next, ptr %header
  %encoded = add i64 %span, 2
  %result = insertvalue %fast.list %xs, i64 %encoded, 1
  store %fast.list %result, ptr %out
  %offset = mul i64 %end, %stride
  %slot = getelementptr inbounds i8, ptr %base, i64 %offset
  ret ptr %slot
grow:
  %new = call ptr @fast_rt_list_grow(ptr %out, ptr %input, i64 %stride, i64 %hint)
  ret ptr %new
}

define internal ptr @fh_packed_at(%fast.list %xs, i64 %i, i64 %stride) alwaysinline {
  %span = extractvalue %fast.list %xs, 1
  %n = ashr i64 %span, 1
  %back = icmp slt i64 %n, 0
  %neg = sub i64 0, %n
  %count = select i1 %back, i64 %neg, i64 %n
  %ok = icmp ult i64 %i, %count
  br i1 %ok, label %read, label %trap
read:
  %head = extractvalue %fast.list %xs, 0
  %negativeIndex = sub i64 0, %i
  %index = select i1 %back, i64 %negativeIndex, i64 %i
  %offset = mul i64 %index, %stride
  %slot = getelementptr inbounds i8, ptr %head, i64 %offset
  ret ptr %slot
trap:
  call void @fast_rt_panic(ptr @.list_bounds)
  unreachable
}
@.list_bounds = private constant [25 x i8] c"packed list index bounds\00"
