; A nonempty cons has span zero. Arrays encode twice their signed length.
; An odd span identifies a forward prefix starting at the allocation base.
%fast.list = type { ptr, i64 }
%fast.array = type { i64, i64, i64 } ; used, capacity, allocating region depth
@fast_rt_region_depth = external global i64
declare ptr @fast_rt_list_grow(ptr, ptr, i64, i64) cold nounwind
declare void @fast_rt_list_reverse(ptr, ptr, i64) nounwind
declare void @fast_rt_list_append(ptr, ptr, ptr, i64) nounwind
declare void @fast_rt_list_concat_n(ptr, ptr, i64, i64) nounwind
declare void @fast_rt_list_concat(ptr, ptr, i64) nounwind
declare void @fast_rt_list_alloc(ptr, i64, i64) cold nounwind
declare void @fast_rt_str_to_chars(ptr, ptr, i64) nounwind
declare void @fast_rt_str_from_chars(ptr, ptr) nounwind

define internal %fast.list @fh_list_tail(%fast.list %xs, i64 %stride, i64 %tailOffset) alwaysinline nounwind {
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
define internal ptr @fh_list_snoc(ptr %out, ptr %input, i64 %stride, i64 %hint) alwaysinline nounwind {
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

define internal ptr @fh_packed_at(%fast.list %xs, i64 %i, i64 %stride) alwaysinline nounwind {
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

define internal %fast.list @fh_list_reverse(%fast.list %xs, i64 %stride) alwaysinline nounwind {
  %head = extractvalue %fast.list %xs, 0
  %span = extractvalue %fast.list %xs, 1
  %empty = icmp eq ptr %head, null
  br i1 %empty, label %ret_empty, label %nonempty
ret_empty:
  ret %fast.list zeroinitializer
nonempty:
  %n = ashr i64 %span, 1
  %is_linked = icmp eq i64 %n, 0
  br i1 %is_linked, label %slow, label %packed
packed:
  %fwd = icmp sgt i64 %n, 0
  %m1 = sub i64 %n, 1
  %p1 = add i64 %n, 1
  %steps = select i1 %fwd, i64 %m1, i64 %p1
  %off = mul i64 %steps, %stride
  %last = getelementptr i8, ptr %head, i64 %off
  %neg2n = sub i64 0, %n
  %rspan = shl i64 %neg2n, 1
  %v0 = insertvalue %fast.list poison, ptr %last, 0
  %res = insertvalue %fast.list %v0, i64 %rspan, 1
  ret %fast.list %res
slow:
  %in_slot = alloca %fast.list
  %out_slot = alloca %fast.list
  store %fast.list %xs, ptr %in_slot
  call void @fast_rt_list_reverse(ptr %out_slot, ptr %in_slot, i64 %stride)
  %rv = load %fast.list, ptr %out_slot
  ret %fast.list %rv
}

define internal %fast.list @fh_list_slice(%fast.list %xs, i64 %off, i64 %len, i64 %stride) alwaysinline nounwind {
  %zero = icmp sle i64 %len, 0
  br i1 %zero, label %ret_empty, label %nonempty
ret_empty:
  ret %fast.list zeroinitializer
nonempty:
  %span = extractvalue %fast.list %xs, 1
  %n = ashr i64 %span, 1
  %back = icmp slt i64 %n, 0
  %neg = sub i64 0, %n
  %count = select i1 %back, i64 %neg, i64 %n
  %ok1 = icmp ule i64 %off, %count
  %rem = sub i64 %count, %off
  %ok2 = icmp ule i64 %len, %rem
  %ok = and i1 %ok1, %ok2
  br i1 %ok, label %do_slice, label %trap
do_slice:
  %head = extractvalue %fast.list %xs, 0
  %neg_off = sub i64 0, %off
  %idx = select i1 %back, i64 %neg_off, i64 %off
  %boff = mul i64 %idx, %stride
  %nhead = getelementptr i8, ptr %head, i64 %boff
  %neg_len = sub i64 0, %len
  %slen = select i1 %back, i64 %neg_len, i64 %len
  %nspan = shl i64 %slen, 1
  %v0 = insertvalue %fast.list poison, ptr %nhead, 0
  %res = insertvalue %fast.list %v0, i64 %nspan, 1
  ret %fast.list %res
trap:
  call void @fast_rt_panic(ptr @.list_bounds)
  unreachable
}

define internal %fast.list @fh_list_append(%fast.list %a, %fast.list %b, i64 %stride) alwaysinline nounwind {
  %ha = extractvalue %fast.list %a, 0
  %ea = icmp eq ptr %ha, null
  br i1 %ea, label %ret_b, label %chk_b
ret_b:
  ret %fast.list %b
chk_b:
  %hb = extractvalue %fast.list %b, 0
  %eb = icmp eq ptr %hb, null
  br i1 %eb, label %ret_a, label %do_app
ret_a:
  ret %fast.list %a
do_app:
  %sa = alloca %fast.list
  %sb = alloca %fast.list
  %so = alloca %fast.list
  store %fast.list %a, ptr %sa
  store %fast.list %b, ptr %sb
  call void @fast_rt_list_append(ptr %so, ptr %sa, ptr %sb, i64 %stride)
  %rv = load %fast.list, ptr %so
  ret %fast.list %rv
}

define internal %fast.list @fh_list_alloc(i64 %n, i64 %stride) alwaysinline nounwind {
  %le0 = icmp sle i64 %n, 0
  br i1 %le0, label %ret_empty, label %chk_fast
ret_empty:
  ret %fast.list zeroinitializer
chk_fast:
  ; Check both factors before computing the allocation. Oversized strides
  ; must reach list_storage's division guard before any multiplication.
  %small_n = icmp ule i64 %n, 1048576
  %stride_m1 = sub i64 %stride, 1
  %small_stride = icmp ult i64 %stride_m1, 1048576
  %small = and i1 %small_n, %small_stride
  br i1 %small, label %fast, label %slow
fast:
  %elems = mul i64 %n, %stride
  %total = add i64 %elems, 24
  %raw = call ptr @fh_alloc(i64 %total)
  %capaddr = getelementptr inbounds %fast.array, ptr %raw, i32 0, i32 1
  %ownaddr = getelementptr inbounds %fast.array, ptr %raw, i32 0, i32 2
  %depth = load i64, ptr @fast_rt_region_depth
  store i64 %n, ptr %raw
  store i64 %n, ptr %capaddr
  store i64 %depth, ptr %ownaddr
  %data_fast = getelementptr inbounds %fast.array, ptr %raw, i64 1
  br label %done
slow:
  %so = alloca %fast.list
  call void @fast_rt_list_alloc(ptr %so, i64 %n, i64 %stride)
  %rv = load %fast.list, ptr %so
  %data_slow = extractvalue %fast.list %rv, 0
  br label %done
done:
  %data = phi ptr [ %data_fast, %fast ], [ %data_slow, %slow ]
  %sh = shl i64 %n, 1
  %sp = or i64 %sh, 1
  %v0 = insertvalue %fast.list poison, ptr %data, 0
  %res = insertvalue %fast.list %v0, i64 %sp, 1
  ret %fast.list %res
}
@.list_bounds = private constant [25 x i8] c"packed list index bounds\00"

; A cons chain is copied once and the second reverse just flips the view.
; Derive the launch count from this very view, never from a user argument.
define internal %fast.list @fh_parallel_pack(%fast.list %xs, i64 %stride) alwaysinline nounwind {
entry:
  %span = extractvalue %fast.list %xs, 1
  %linked = icmp eq i64 %span, 0
  br i1 %linked, label %pack, label %borrow
pack:
  %rev = call %fast.list @fh_list_reverse(%fast.list %xs, i64 %stride)
  %forward = call %fast.list @fh_list_reverse(%fast.list %rev, i64 %stride)
  ret %fast.list %forward
borrow:
  ret %fast.list %xs
}
