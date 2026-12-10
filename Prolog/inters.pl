sicstus_module(inters, [final_assignment/13, make_intermediates/12,
			expand_library/2, expand_special_role/3,
			macro_expansion/2, fragment_expansion/5, function/4,
			promote_unit/2, same_context/2,
			wait_for_submodels/2, get_dims_from_loops/3, loops/1,
			inherently_bound/1, make_inds_for/4, pointer_from/2,
			with_capt/4]).

sicstus_use_module([library(lists), sp_only, ame_gen, units, utility]).

final_assignment(Expr, Sm, DestRef, Swaps, SmStep, Step, ExtInters, Used, 
                 NewFormula, Setups, Context, Prereqs, NewInters) :-
        DestRef =.. [elt, DestPathForm, Target, XUnits-Dims],
    % works round SWI bug that deassembles pred if 1st clause is X=Y
	copy_term(DestPathForm, DestPath),
	
	catch((replace_subexps(Expr, inters, insert_paths,
			       sub(Sm, DestRef, Swaps, SmStep),
			       top_down, Substs, FullExp),
	       make_intermediates(FullExp, Sm, [Target], DestPath, BackSwap,
				  ExtInters, [], Step, Used, Units, AllInters,
				  part_result(SourceContext, AllSetups, Args,
					      Formula))), Prob,
		     report(Sm, Prob)),

	ensure_loops_happen(SourceContext),
	get_model_and_loops(SourceContext, DestPath, SourceLLoops, _),
	remove_outside_refs(SourceLLoops, SourceLoops),
	append(SourceLoops, DestPath, BaseContext),
	(swap_back(BaseContext, BackSwap, FContext, no_dim), !;
	throw(cannot_make_context(Target, BaseContext, BackSwap))),

	/* Any actions without time step set to component default need it set
	to submodel default */
	all(inters, set_free_step, [build(AllSetups), unify(SmStep)]),
	
	/* If managing units, apply conversion; error message brilliant */
	get_dims_from_loops(SourceLoops, _, SourceInds),
	(m_update><applies_in(Sm, eqn_units, 'Yes'),
	    \+ ((Units = real;  promote_unit(Units, 1)), Substs = []),
	    % No conv if dimensionless and no params/timerefs
	    \+ promote_unit(Units, XUnits),
	    (get_conversion(Formula, Units, XUnits, ScaledF);
	        \+ promote_unit(Units, 1),
	        % if eqn dimensionless, use conversion if poss and succeed
	        check_and_report_units(Units, PhysDims, _),
	        check_and_report_units(XUnits, XPhysDims, _),
		report(Sm, mismatched_dimensions(XUnits, XPhysDims,
						 Units, PhysDims))), !;
	ScaledF=Formula),
	/* now check for assignment from an idler. This will be eleminated. */
	(ScaledF = Formula,
	    Formula = arr(_, Idle, SourceInds),
	    Args = [made_at(Idle, _)],
	    \+ assigned_in_vm_subloop(Formula, FContext, AllSetups),
	    select(instance(internal, _,_, Idle, _-Dims),
		   AllInters, NewInters),
	    replace_subexps(AllSetups, inters, swap_vars,
			    switch(Idle, Target), top_down, _, SubbedSetups),
	    select(make(Target, Prereqs, Context, RealStep, NewFormula),
		   SubbedSetups, Setups),
            % OK, stopgap: do not remove inter if an action that builds it
            % takes place outside the current loop...
	    \+ (member(Prereq, Prereqs),
		member(make(Prereq, _, PContext, _,_), Setups),
                \+ suffix(Context, PContext)),
	    % do not de-idle if 1st assign done less often;
	    % could do if step were passed back from here
	    RealStep >= Step, !;
	[NewInters, Context] =
	[AllInters, FContext],
	    pointer_from(DestPath, DestPtr),
	    get_dims_from_loops(SourceLoops, _, Inds),
	    NewFormula = [assign(arr(DestPtr, Target, Inds), ScaledF)],
	    (FContext = BaseContext ->
		 Setups = AllSetups,
	         AllArgs = Args;
	     Setups = [make(backgnd(Target), [], BaseContext, Step,
			    [assign(arr(DestPtr, Target, Inds), 0)])
			   | AllSetups],
	         AllArgs = [backgnd(Target) | Args]),
	add_extra_dependencies(Context, DestPath, AllArgs, Prereqs)).

ensure_loops_happen(Context) :-
    member(sm(_,_,_, fm_loop(Inds, _,_,_)), Context),
    member(Ind, Inds),
    var(Ind),
    Ind = glob(_,_),
    ensure_loops_happen(Context);
    true.
	 
set_free_step(make(_,_,_, OrigStep, _), Step) :-
    var(OrigStep) -> OrigStep = Step; true.

report(Comp, Prob) :-
	find_all_comps(Parent, Comp),
	caption_for(Comp, In),
	caption_for(Parent, Out),
	retractall(error_free(build)),
	(query(conversion_failure(In, Out, Prob), warning, execution,
	      [ok, show_full], ok);
	 replace_subexps(Prob, dialogue, collapse_params,
			 _, top_down, _, TidyProb),
	    query(TidyProb, info, execution, [ok], _)),
	throw(aborted).

assigned_in_vm_subloop(Formula, FContext, AllSetups) :-
	member(make(_,_, MoreLoops, _, Acts), AllSetups),
	member(assign(Formula, _), Acts),
	append(ExtraLoops, FContext, MoreLoops),
	member(sm(_,_,_, vm_loop(_,_,_,_)), ExtraLoops).

insert_paths(sub(Sm, DestRef, Swaps, Step), Var, NewVar, Recurse) :-
	(Var = input(Location, PathExp, Link, Units),
	    m_update><analyze_array(Units, Type, _);
	Var = PathExp,
	    /* from compartment expressions -- used? -- and dest ref */
	    [Location, Link, Type]=[in_hierarchy, none, SourceType]),
	PathExp = elt(RealPathForm, Ref, SourceType-DimTypes), !,
	    all(ame_gen, enum_type_ref, [build(DimTypes), unify(Sm),
					 build(Dims), build(Nm), build(_)]),
	    make_inds_for(Dims, Nm, LocalLoops, Inds),
	    % Nm in case its size is used to make an array in which place_in()
	    % must have ET units
	    copy_term(RealPathForm, RealPath),

% for special roles, change or augment the part of the path common to the
% dest and source, which should be the model with special properties
	    (DestRef = elt(DestPathForm, _,_),
	        suffix(CommonForm, DestPathForm),
	        append(Tail, Common, RealPath),
	        \+ (\+ Common = CommonForm), % check they unify but do not do it
	        Common = [sm(Name, A, B, C) | Rest],
	        (Location = up_hierarchy,
		    append(Tail, [sm(outside(Name), A, B, C) | Rest], Path),
		    Wait = [],
	            pointer_from(Path, SmPtr);
				% use values from all instances -- need to
	     % stop loops matching by changing representation of bound
		  member(Location, [in_8_nbrs, in_6_nbrs]),
		    append(Tail, [sm(Name, D, B, nbrs),
				  sm(Name, A, D, C) | Rest], Path),
		    suffix(Top, Rest), Top = [sm(_,_,_,_) | _],
		    Wait = [enumerate(Name)], % wait till all set before use
	            BackSwap = values_from_base(Top),
	            pointer_from(Path, SmPtr);
		  Location = in_offspring,
		    append(Tail, [sm(Name, A, _Fr, C) | Rest], Path),
		    Wait = [],
		    BackSwap = path_substitution([sm(Name, A, B, C)],
		      [sm(Name, D, B, progen), sm(Name, A, D, C)], 
		      pop),
	            pointer_from(RealPath, SmPtr);
		  member(Location, [by_shared_sizes, in_base, in_assoc]),
		    Link = source_path_edit(_Reln, MatchDest, MatchSrc, SubbedSrc),
		    Wait = [],
		    append(MatchSrc, Tail),
		    append(MatchDest, Head), 
		    append(SubbedSrc, NewTail),
		    append(NewTail, Common, Path),
		    BackSwap = with_dest_path(Head),
		    pointer_from(Path, SmPtr)), !;
	     % the last bit will stop these roles being used in same eqn as
	     % assoc roles, which may be sensible
	     member(Link, [none, outside]),
	     % outside just means value is outside population containing channel
	        pointer_from(RealPath, SmPtr),
		Wait = [],
		Path = RealPath;
	    member(path_substitution(Base, Assoc, Link), Swaps),
	        pointer_from(RealPath, SmPtr),
	        Wait = [],
		(Location = in_base,
/* precaution removed because it only works when getting stuff from looked-up
		    model, actually you cannot get stuff from elsewhere in
		assoc model either, and it caused...shall we say...difficulties
		when the condition was not actually a lookup
		    find_name_host(Link, LinkWithAttrs),
		    (\+ m_class><LinkWithAttrs has_attribute can_lookup of 1, !;
			Assoc = [sm(OneSided, _,_,_) | _],
			LookupWait = enumerate(OneSided)),  */
		    % ensure_separate(Base, Assoc, SepBase),
		    suffix(BaseFrag, Base), /* longest first */
		    append(BaseSide, Top, RealPath),
		    append(Deeper, BaseFrag, BaseSide), !,
		    pointer_from(Top, Ptr),
		    pointer_to(Assoc, Ptr),
		    append([Deeper, Assoc, Top], Path),
		    BackSwap = values_from_base(Path); % was Top till 2014
		Location = in_assoc,
		    append(Assoc, Top, AssocPath),
		    append(Deeper, AssocPath, RealPath),
		    append([Deeper, Base, Top], Path),
		    BackSwap = path_substitution(Base, Assoc, Link))),
	    append(LocalLoops, Path, Loops),
	    NewVar = param(arr(SmPtr, Ref, Inds), Type, Loops, BackSwap, Wait),
	    Recurse = 0;
%	m_update><get_solo_list_depth(Var, DimExp),
%	    m_update><build_array(any, Dims, DimExp),
%	    make_inds_for(Dims, Loops, _),
%	    NewVar = use_inter(Var),
	    /* just to make sure same var is used for name each occurrence...
	    section removed because it should not be if there are separate
	    uses of same explicit var, e.g., in multiple macro functions */
%	    member(instance(internal, inter(_,_, Loops), NewVar,_, _),
%		   InterInputs),
%	    Recurse = 0;
	Var = channel_is(input(in_hierarchy, 
			       elt(RealPathForm, Ref, _), Link, _)),
	/* Outrageous hack -- for channel nodes of an ancestor
submodel, the link parameter is set to 'outside' if they count as
outside, so in this case we add the submodel level for their submodel,
enabling the channel ID to be got from it */
            copy_term(RealPathForm, RealPath),
	    (Link = outside, !,
		UsePath = [_ | RealPath];
	    UsePath = RealPath),
	    NewVar = channel_is(param(arr(_, Ref,_),_, UsePath,_,_)),
	    Recurse = 0;	  
/* inter all index refs because they become useless if context swapped? Once I
	    figure out how to stop that buggering up base instance lookup...
	Var = index(_), !,
	    NewVar = make_inter(Var, index),
	    Recurse = 0; */
	Var = dies_of(input(Location, PathExp, Link, _Units)), !,
	% Reference already moved to spare node by instance_of, just need to
	% fix units now
	    NewVar = input(Location, PathExp, Link, boolean),
	    Recurse = 1;
	Var =.. [TimeFn, TimeArg],
	    member(TimeFn, [time, dt]), member(TimeArg, [0, '']), !,
	    NewVar =.. [TimeFn, Step], % do here rather than pass sm time to m_i
	    Recurse = 0;
	Var = prev(N),
	    (N < 1,
		NewVar = DestRef;
	    M is N-1,
		NewVar = last(prev(M))), !,
	    Recurse = 1.

/* now done as before by returning top submodel context with values_from_base
ensure_separate(Base, Assoc, SepBase) :-
	append(InBase, [Top], Base),
	append(InAssoc, [Top], Assoc) ->
	(Top = sm(Name, PO, PI, LS) ->
	    NewTop = sm(outside(Name), PO, PI, LS);
	  NewTop = Top),
	ensure_separate(InBase, InAssoc, InSepBase),
	append(InSepBase, [NewTop], SepBase);
	SepBase = Base.
*/
:- dynamic(macro_expansion/2).
:- dynamic(fragment_expansion/5).

wrap_fp(Arg, TB, Wrapped) :-
    integer(Arg) ->
	Wrapped = Arg;
    Wrapped = macro_parameter(Arg, TB).

expand_library(Var, Expanded) :-
	shed_dummy_args(Var, Fn),
	Fn =.. [MxOp | Args],
	lower_if_needed(MxOp, Op),
	length(Args, Arity),
	member(MacroMatch, [right, bad_format /*, bad_arity */]),
	% do not fail with wrong arg count, there may be a matching builtin
	macro_expansion(Orig, (UseVar --> NewVar)),
	(MacroMatch = right,
	 (Orig = 'System' ->
	      UseVar = Fn,
	      Expanded = NewVar;
	  all(inters, wrap_fp, [build(Args), unify(ThenBuilding),
				  build(WrappedArgs)]),
	  UseVar =.. [Op | WrappedArgs],
	  Expanded = macro_instance(NewVar, ThenBuilding)), !;
	 UseVar =.. [Op | GoodArgs],
	    (MacroMatch = bad_format,
		length(GoodArgs, Arity),
		% e.g., if arg of 'if' has no 'then'
		throw(wrong_format_of_args(Var, Op, Args, GoodArgs));
	    MacroMatch = bad_arity,
		length(GoodArgs, FnArity),
		throw(wrong_no_of_args(Var, macro, Op, Arity, FnArity)))).

/* These have just been moved to macro_expansions so if statements can
	    be used in other macros
	do_once(_, Var, ToDo, _),
	    NewVar = keep_from_reset(ToDo).
	Var = (if Bool then IfCl), !,
	    NewVar = (Bool?IfCl);
	Var = (ThenCl else ElseCl), !,
	    NewVar = (ThenCl><ElseCl);
	Var = (ThenCl elseif Bool then IfCl), !,
	    NewVar = (ThenCl:(Bool?IfCl));
	Var = choose(Bool, V1, V2), !,
	    NewVar = (Bool?V1:V2). */

% not used for now, we will loop over nbr list 
expand_special_role(Param, LinkSpecs, Fn) :-
	member(SpecialSpec-GeneralSpec,
	       [input_link(id(Arc,_,Role),_,Param,_,_)- % parse time
		input_link(id(Arc,_,UseRole),_,UseParam,_,_),
		input_pair(Param, Arc,_, input(Role, _,_,_))- % build time
		input_pair(UseParam, Arc,_, input(UseRole, _,_,_))]),
	member(SpecialSpec, LinkSpecs),
	member(Role-UseRole-Fn,
	       [in_8_nbrs-up_hierarchy-in_8_nbrs(UseParam),
		in_6_nbrs-up_hierarchy-in_6_nbrs(UseParam)]), % add more here
	member(GeneralSpec, LinkSpecs).

read_library_funx(Done) :-
	retractall(macro_expansion(_Cat, _Line)),
	% in case I ship it after a run
	assert(macro_expansion('System', (if Bool then ThenCl else ElseCl -->
			       choose(Bool, ThenCl, ElseCl)))),
	assert(macro_expansion('System', (if Bool then ThenCl elseif IfCl -->
			       choose(Bool, ThenCl, if IfCl)))),
%	assert(macro_expansion('Built-in', (choose(Bool, ThenCl, ElseCl) -->
%					       (Bool?ThenCl><ElseCl)))),
	output><safe_tcl_eval([set, '::SIMILE_PATH'], BaseDirStr),
	name(BaseDir, BaseDirStr),
	append_atoms(BaseDir, '/Functions/', FnMatch),
	read_func_tree(FnMatch, FnMatch, 'Built-in', BuiltIns),

	state><use_pref_dir(UserStuff),
	append_atoms(UserStuff, '/Functions/', UserFns),
	read_func_tree(UserFns, UserFns, 'Local', Local),
	append(BuiltIns, Local, Done).

read_func_tree(TopDir, AllDirs, BuiltIn, Done) :-
	name(AllDirs, AllDirsStr),
	    (suffix(".pl", AllDirsStr),
		read_func_file(AllDirs, TopDir, BuiltIn, Done);
	      suffix(".sml", AllDirsStr),
		load_fragment_macro(AllDirs, TopDir, BuiltIn, Done)), !;
	append_atoms([AllDirs, /, *], DeepTpt), % avoid start-comment sequence
	    output><list_matching_files(DeepTpt, DeepDirs),
	    all(inters, read_func_tree, [unify(TopDir), build(DeepDirs),
					 unify(BuiltIn), append(Done, [])]).

load_fragment_macro(AllDirs, Context, Category, [FnEntry]) :-
	name(AllDirs, AllDirsStr),
	append(Rootname, ".sml", AllDirsStr),
 	% parse the file name for metatdata
	[Sl, Cm, Pt] = "/,.",
	split_into_list(Rootname, Sl, Levels),
	suffix([Tail], Levels),

	% create relative path for listings
	name(Context, ContextStr),
	append(ContextStr, RelFile, Rootname),
	append(Nesting, [Sl | Tail], RelFile),

	split_into_list(Tail, Cm, [FunctorStr, Returns | Args]),
	name(Functor, FunctorStr),
	split_into_list(Returns, Pt, [OutNodeStr | OutHooks]),
	name(OutNode, OutNodeStr),
	( % first case: output field and therefore arg fields have suffixes
	  % giving units etc e.g., recipro,recip.r,value.r.sml
	all(inters, match_to_pl_vars,
	     [build(OutHooks), unify(V),
	      build([OutGT | _]), build([_OutURef | _OutDimRefs])]), !,
	    all(inters, split_into_list, [build(Args), unify(Pt),
					  build(Splists)]),
	    all(inters, convert_formal_params,
		[build(Splists), unify(V), build(Params), build(ArgTypes)]),
				% export guide types
	    dialogue><make_arg_list(ArgTypes, String),
	    sicstus_format_to_chars("{~a {~s}} fragment ~a (~s) returns ~a",
				    [Category, Nesting, Functor, String, OutGT],
				    FnChars);
	  % 2nd case: only names included e.g., recipro,recip,value.sml
	    all(user, name, [build(Params), build(Args)]),
	    sicstus_format_to_chars("{~a {~s}} fragment ~a",
				    [Category, Nesting, Functor],
				    FnChars)),
	    
	name(FnEntry, FnChars),
%	m_update><make_blind_toplevel(AllDirs, TopLevel), 
	(Category = 'Local' ->
	     length(Params, Arity),
	     check_for_clash('model fragment function definition', Functor, Arity, AllDirs);
	 true),
	assert(fragment_expansion(Category, AllDirs, Functor, OutNode, Params)),
	add_comment_for_fn(AllDirs, Functor).

check_for_clash(Type, Name, Arity, Found) :-
    lower_if_needed(Name, Functor),
    length(ParamsToCheck, Arity),
    (builtin(_Field, Functor, _Result, ParamsToCheck),
     Category = 'built-in',
     AllDirs = implicit;
     function(Category, Functor, _, ParamsToCheck),
     AllDirs = unknown;
    fragment_expansion(Category, AllDirs, Functor, _OutNode, ParamsToCheck);
    Function =.. [Functor | ParamsToCheck],
     macro_expansion(Category, (Function --> _Defn)),
     AllDirs = unknown), !,
    query(defn_clash(Found, Type, Name, Arity, Category, Functor, AllDirs),
	  warning, user_defns, [ok], _);
    true.

add_comment_for_fn(FilePath, Fn) :-
    open_native(FilePath, read, Stream),
    % assume it is Prolog declarations in utf-8
    user><reopen_stream_internally_formatted(Stream, Stm, no),
    catch((read(Stm, _Header),
    read(Stm, _Roots),
    read(Stm, Props)), _, Props = none),
    close_internally_formatted_stream(Stm),
    Props = properties(PropPairs),
    member(comment-Comment, PropPairs),
    output><safe_tcl_eval([set, br(write('::msgs'(Fn))), br(Comment)], _R), !;
    true.
    
split_into_list(Joined, Link, Separated) :-
	append(One, [Link | Many], Joined), !,
	split_into_list(Many, Link, Multi),
	Separated = [One | Multi];
	Separated = [Joined].

match_to_pl_vars(GridRef, Map, GuideType, Tile) :-
	nth0(Y, "abinr", Row),
		nth0(Y, [all, boolean, int, ordinal, real], GuideType),
	append([Row], Col, GridRef),
	(Col = [], !; % no digit means type unconnected with others
	  name(X, Col),  % deprecated for numbers but cross platform
	    nth0(Y, Map, RowVars),
	    nth0(X, RowVars, Tile)).

convert_formal_params([VPNameStr | GRs], V, VPName, VPType) :-
	name(VPName, VPNameStr),
	all(inters, match_to_pl_vars,
	[build(GRs), unify(V), build([VPType | _]), build([_UTile | _DTiles])]).
					     
read_func_file(File, Context, BuiltIn, Done) :-
	open_native(File, read, Stream),
	user><reopen_stream_internally_formatted(Stream, Stream3, EuContents),
	
	name(File, FileStr),
	append(Base, ".pl", FileStr),
	name(Context, ContextStr),
	append(ContextStr, NameStr, Base),
	name(Name, NameStr),
	read_funcs(Name, Stream3, EuContents, BuiltIn, Done).

swallow_to_chars(Stream, Contents) :-
	get_code(Stream, C),
	(C = -1, !,
	    close(Stream),
	    Contents = [];
	  swallow_to_chars(Stream, Tail),
	    Contents = [C | Tail]).

read_funcs(File, Stream, Text, Category, Done) :-
	catch(read_term(Stream, Line, [variable_names(VPrs)]), WrongUDF,
		     make_nice_error_message(Text, WrongUDF, Bug)),
	(nonvar(Bug), !,
	    query(user_fn_misparse(File, Bug), warning, user_defns, [ok], _),
	    read_funcs(File, Stream, Text, Category, Done);
	 Line == end_of_file, !,
	    close_internally_formatted_stream(Stream),
	    Done = [];
	all(user, call, [build(VPrs)]),
	(Line = (Macro --> Defn),
	    Type = 'macro definition',
	    Macro =.. [Functor | ArgTypes], % for message
	    Action = add_macro(Category, Macro=Defn, _Op),
	    append_atoms(['{', Category, ' {', File, '}} ', macro, ' ', Functor],
			 FnEntry);
	(Line = sample(Functor, ReturnType, ArgTypes),
	    assert(sample(Functor));
	 Line = function(Functor, ReturnType, ArgTypes)),
	    Action = assert(function(Category, Functor, ReturnType, ArgTypes)),
	    Type = 'procedural function definition',
	    % assert(use_tcl_proc_for(Functor)), !, [can now use in exprs]
	    dialogue><spell_out([ReturnType | ArgTypes], 1),
	    dialogue><make_arg_list(ArgTypes, String),
	    sicstus_format_to_chars("{~a {~a}} procedure ~a (~s) returns ~w",
		[Category, File, Functor, String, ReturnType], FnChars),
	    name(FnEntry, FnChars)),
	    (Category = 'Local' ->
	     length(ArgTypes, Arity),
	     check_for_clash(Type, Functor, Arity, File);
	     true),
	    call(Action),
	    read_funcs(File, Stream, Text, Category, More),
	    (File = 'Hidden', Done = More;
		\+ File = 'Hidden', Done = [FnEntry | More]);
	member(Line, [baseline(_,_), unit_definition(_,_), longhand(_,_)]), !,
	    % use asserta so user-supplied definitions override system ones
	    units><asserta(Line),
	    read_funcs(File, Stream, Text, Category, Done);
	  Line =.. [LFunctor | LArgs],
	    query(bad_user_fn_format(File, Line, LFunctor, LArgs), warning,
		  user_defns, [ok], _),
	    read_funcs(File, Stream, Text, Category, Done)).

add_macro(Category, Macro=Defn, Op) :-
	% Only allow free vars in function template -- fix them all then
	% replace those in template with free ones
	% get rid of dummy argument
	shed_dummy_args(Macro, Fn),
	(atom(Fn), !,
	    Op = Fn,
	    NewLine = (Fn --> Defn),
	    Pairs = [];
	  Fn =.. [Op | Args],
	    Line = (Macro --> Defn),
	    replace_subexps(Line, inters, free_params,
			    switch(Args, _), top_down, Pairs, NewLine)),
	(member(var_pair(Param, NewParam), Pairs), NewParam == Param, !,
	    query(unused_macro_param(Line, Param), warning, user_defns,
		  [ok], _);
	  assert(macro_expansion(Category, NewLine))).

shed_dummy_args(Op, NewOp) :-
	Op =.. [Fn | Args],
	    member(Args, [[], ['']]), !,
	    NewOp = Fn;
	NewOp = Op.

free_params(switch(Fixed, Var), Arg, ArgVar, 0) :-
	var(Arg), !; % in case someone used an underscore
	m_update><get_solo_list_depth(Arg, _),
	(nth(N, Fixed, ArgConst),
	    \+ var(ArgConst), % in case some b**** used an underscore
	    Arg = ArgConst,
	    nth(N, Var, ArgVar);
	ArgVar = Arg).

/*
make_intermediates: This introduces variables for any intermediate results
required while evaluating a variable. The process is explained in great detail
in exec_contexts.txt. Meantime, here is the list of arguments: */

make_intermediates(
    Source, /* representation of the formula we are trying to evaluate */
    SubId, /* Id of expression, needed for evaluating enumerated types */
    Target, /* The variables we are making, we may have to wait for them before
		  saving something for next step */
    DestPath, /* a list giving the context in which we are attempting to
		  assign the result */
    BackSwap, /* a list of triplets of base model hierarchy, associated model
		  hierarchy and the last (?) section of the link between
		  them. Decides what loop we do the evaluation in. */
    PrevInters, /* Variables added so far for intermediate results for this
		  node. Used to substitute bits of the expression that have
		  already been given one. */
    BuildingArrays, /* Dimensions of arrays being built by explicit
		  makearray(...) functions, needed for choosing the right
		  context for place_in(...) and setting the dimensions of
		  intermediate results */
    Step, /* Time step for the current submodel, to be copied into any new
		  instructions generated. 'dummy' if just checking syntax */
    Used, /* A list of variable names for the target language that have been
                  used so far */

    Units, /* Base units required for result. Needed for
		  intermediate variables and when I use this
		  function to parse equations as they are entered */
    NewInters, /* A list for variables which must now be added to the
		  model to hold intermediate results */
    part_result( /* bag up the result parameters we will be making sets of */
    SourceContext, /* A context in which we can calculate the formula that
		  this procedure generates */
    Setups, /* Instructions that must be executed before this formula */
    Args, /* A list of variables used in the formula */
    SourceRef) /* the formula we finally generate */
		  ) :-
	/* zeroth case: we have already made an intermediate variable for
	a subexpression that matches this one: need to save loops as well
	as context!! Cannot do this with randoms (other than in explicit
	inters), which should all be different. */
	/* Source = make_inter(Payload, Ref); */
	% make_inter functor should force us to make one
	Inter = instance(internal, inter(_, UseWhere, _), Source, _,_),
	DestPath = [sm(TgtLangName, _,_,_) | _],
	\+ \+ member(TgtLangName, UseWhere),
	member(Inter, PrevInters),
	\+ contains_something(random, Source, _), !,
	    NewInters = PrevInters,
	    Setups = [],
	    refer_inter(Inter, DestPath, BuildingArrays,
			Units, SourceContext, Args, SourceRef);

	/* first case: a reference to another variable. If we are referring to
	a variable via a 'back swap' i.e., it comes from an associated model
	via an exclusive role, then we cannot use any variables from other
	associated or base models. BackSwap keeps track of this constraint.*/

	copy_term(Source,
		  param(UseRef, SrcUnits, SourceLoops, TermSwap, Wait)), !,
	    /* very selective unification needed to feed back right dims to
	    parameter info (in case it is a ref to final result) but not
	    indices (because they may differ between references) or var names
	    (so they get instantiated and declared in each procedure) */
	((nonvar(TermSwap), TermSwap = with_dest_path(OrigMatch),
	  append(OrigMatch, _, DestPath),
	  BackSwap = values_from_base(_); % jam context swap
	  TermSwap = BackSwap;
	  TermSwap = values_from_base(Tx), BackSwap = values_from_base(Bx),
	  longest_path([Tx, Bx], _One)), !,
		SourceRef = UseRef,
	    Source = param(_, SrcUnits, OrigLoops, _,_),
	    remove_physical_units_if_disabled(SubId, SrcUnits, Units),
	    /*(Step = dummy, !,
		Units = OrigUnits;
	    unmake_enum_units(OrigUnits, Units)), !, */

	    (\+ var(Units),
	    member(Units, [n(Type), a(Type)]),
	    \+ member(Type, [rect_nbr, hex_nbr]),
	    \+ ame_gen><resolve_enum_type(_, SubId, _, Units, _), !,
		throw(no_local_defn_for_type(Type, SubId));
		
	    get_dims_from_loops(OrigLoops, Dims, _)),
	    /* get_actual_sizes(SubId, Dims, _,_,_), just a check */
	    get_dims_from_loops(SourceLoops, Dims, _),
			    
	    SourceRef = arr(_, Var, _),
	    SourceLoops = SourceContext,
	    swap_back(SourceContext, TermSwap, ParamContext, _),
		/* a typical parameter: made_at(...) will be linked to it at
		the appropriate looping level in remove_idlers */
	        (([Var | _] = Target; 	% it cannot be a condition of itself,
		  nonvar(Units), % or its structure if a compartment or event
		  member(Units, [diffs, evt_diffs, class_template(delay, _)])),
		 !, Args = [];
		(suffix([sm(_,_,_, nbrs), _Host | ParamTail], ParamContext), !,
		 % nbr list allows us to look forward in submodel array so be
		 % sure to restart loops before using values from it
		    get_model(ParamTail, ReadyContext);
 		  TermSwap = values_from_base(ReadyContext),
 		 % ReadyContext ensures values not used until base model exited,
 				% in case assoc is a child of base
 		    nonvar(ReadyContext), !;
		  ReadyContext = ParamContext),
		 Args = [made_at(Var, ReadyContext) | Wait]),
	        /* note that for the time being the made_at condition is thrown
	           away */
	    (member(sm(TgtLangName, _,_,_), SourceLoops), !,
	     all(inters, keep_name_in_context,
		 [unify(TgtLangName), build(PrevInters)]);
	     true),
	    Setups = [],
	    NewInters = PrevInters;
    /* Unable to merge this parameter's execution loop with what went before.
		Make an intermediate variable for it instead. */
	UseRef = arr(_, Var, _),
	    make_intermediates(make_inter(Source, Var), SubId, Target, DestPath,
	    BackSwap, PrevInters, BuildingArrays, Step, Used, Units, NewInters,
	    part_result(SourceContext, Setups, Args, SourceRef)));
	
	/* second case: a cumulative function. For the cases count and exists.
	where the result does not depend on the actual values being checked,
	we put in a dummy reference to them to make sure the increment takes
	place in the source loop. */
	(cumulative(Source, Epsilon, InitVal, IncrOp, Wee, Muckle);
	 member(Source, [count(Epsilon), end(Epsilon)]);
	Source = with_least(Epsilon, Payload),
		InitVal = Muckle,
		IncrOp = min;
	Source = with_greatest(Epsilon, Payload),
		InitVal = Wee,
		IncrOp = max;
	member(Source, [make_inter(Epsilon, Ref), at_phase(Ph, Epsilon),
			at_phase(Epsilon), last(Epsilon), 
			in_preceding(Epsilon), in_progenitor(Epsilon),
			exists(Epsilon)]),
	    MadeDim = new_dim),
% Before cutting, reject dummy arg so default fun handler gives sensible mess
	\+ Epsilon = '', !,

	/* If we are making an explicit intermediate variable then we
	do NOT want it to have a different value each time we go round a loop!
	Or do we...probably yes actually if making it inside a makearray. But
	don't use extra dims if values will all be the same...actually dont
	do it anyway, is just too hard

	5.5 solution: use random, not individuates, because they are
	all in the same submodel instance...no, get more x-plicit...*/
	
	(contains_something(individuates_elements, Source, PrevInters), !,
	    NowBuilding = BuildingArrays;
	NowBuilding = []),
	
	Source =.. [Functor | _],
	Target = [InnerTgt | _],
	(Functor = make_inter, !,
	    UseSource = Ref,
	    sicstus_format_to_chars("~w_for_~a", [Ref, InnerTgt], TotalNameStr);
	UseSource = Source,
	    sicstus_format_to_chars("~a_~a", [InnerTgt, Functor], TotalNameStr)),
	name(TotalNameBase, TotalNameStr),
	generate_name(c, TotalNameBase, TotalName, Used),

	copy_term(DestPath, TotalPath),
	(member(Functor, [in_preceding]), !,
	    trim_one_multi_instance(DestPath, CompPath),
	    copy_term(CompPath, OuterPath), % Use to read stuff out
	    append(Exited, OuterPath, TotalPath);
	CompPath = DestPath,
	    OuterPath = TotalPath),
	copy_term(CompPath, InterPath),
	(var(Payload), !,
	    IncrAct = assign(FillRef, IncrExpr),
	    TXUnits = Units,
	    make_intermediates(Epsilon, SubId, [TotalName | Target], TotalPath,
			       SubSwap, PrevInters, NowBuilding, Step, Used,
			       ArgUnits, OldInters,
			       part_result(SubContext, OldSetups,
					   OldArgs, IncrementRef));
	 append_atoms(InnerTgt, '_payload', PayloadNameBase),
	    generate_name(c, PayloadNameBase, PayloadName, Used),
	    IncrAct = cond_assign(arr(TotalPtr, PayloadName, FillInds),
				  IncrementRef, PayloadRef, IncrOp, FillRef),
	 make_subexps([Epsilon, Payload], SubId,
				   [TotalName | Target],
				   TotalPath, SubSwap, PrevInters, NowBuilding,
				   Step, Used, [TXUnits, ArgUnits], OldInters,
				   _, [], SubContext, OldSetups, OldArgs,
				   [IncrementRef, PayloadRef])),
	get_model_and_loops(SubContext, TotalPath, SubLLoops, _),
	remove_outside_refs(SubLLoops, SubLoops),

	/* choose a location for Total where it will be visible in the
	destination path .... need to make sure it does not contain any
	of the pointer references from the source */
	swap_back(TotalPath, SubSwap, WritePath, MadeDim),
	flatten(SubLoops, FlatLoops),
	append([FlatLoops, NowBuilding, WritePath], WriteContext),

	pointer_from(OuterPath, TotalPtr),
	pointer_from(InterPath, SourcePtr),

	(var(MadeDim), !, /* Summing over something other than a bunch of
	                  assoc models */
 	    (break_at_last_loop(SubLoops, TailLoops, SumLoop, _ItemLoops);
		Source =.. [Fn, Arg],
		throw(needs_array_or_list(Fn, Arg)));
	TailLoops = SubLoops),

	/* Total must have same dims as one element of its arg,
	so lets work that out... */
	(member(Functor, [count, end]),
	    (nonvar(SumLoop), SumLoop = [set(_, loop(ODim, Units))],
 		(nonvar(Units); % enum type is provided only when building
		 integer(ODim),
 		    Units = const_int;
 		 atom(ODim), \+ ODim = records,
 		    (Functor = end -> Units = a(ODim);
		       Units = n(ODim))),
		(Units = const_int, Functor = end,
		       m_update><applies_in(SubId, index0, 'Yes') ->
		     SourceRef is ODim-1; SourceRef = ODim),
		UsingDim = true;
	    Units = int,
		(Functor = end -> throw(only_works_on_array(end, Epsilon));
		    true),
	        InitVal = 0,
	        IncrExpr = FillRef+1,
		append(NowBuilding, DestPath, ReadyContext)), !;
	member(Functor, [make_inter, last, 
			 in_preceding, in_progenitor, at_phase]), !,
	    InitVal = 0,
	    IncrExpr = IncrementRef,
	    (UseSource = trigger_magnitude('') ->
		units_for_trigger_mag(SubId, Units-_RefDims);
	     Units = ArgUnits),
	    ReadyContext = ClearContext;
	member(Functor, [with_least, with_greatest]), !,
	    append(NowBuilding, DestPath, ReadyContext),
	    IncrExpr =.. [Functor, Epsilon, Payload], % either arg can vary
	    Units = ArgUnits;
	IncrExpr =.. [IncrOp, IncrementRef, FillRef],
	    (Functor = any, ArgUnits = cond_spec, !,
		[RUnits, ArgTemplate] = [cond_spec, cond_spec];
	     member(Functor, [(*), (/), (^), pow]), % avoid physical units
	        [RUnits, ArgTemplate] = [1, 1];
	     fn_or_op(IncrOp, _, RUnits, [RUnits, ArgTemplate])),
	    append(NowBuilding, DestPath, ReadyContext),
	    		    /* first, check my units are right... */
	    retractall(trying_units(_)),
	    assert(trying_units(ArgTemplate)),
	    promote_arg(ArgUnits, ArgTemplate, Phys, 1),
	    physical_if_defined(RUnits, Phys, Units);
		 % complain about last set of units tried, = most general?
	    retract(trying_units(ArgTemplate)),
	    throw(mismatched_units(Functor, Source, ArgUnits, ArgTemplate))),
	get_dims_from_loops(TailLoops, TotalDims, LoopInds),

	/* get limit values for least and greatest -- should use limits.h
	but no such for tcl and doesnt have float limits anyway, so...

	Actually it is unsound taking the very end value as a bit of
	arithmetic can push it over the edge, so these two ints are midrange
	for their signs */
	(\+ member(Functor, [least, greatest, with_least, with_greatest]), !;
	promote_unit(TXUnits, int), !,
	    [Wee, Muckle] = [-268435455, 268435455];
	[Wee, Muckle] = [-1.0e100, 1.0e100]), 

	(\+ (member(Dim, TotalDims),
		member(VarDim, [var, records]),
		Dim == VarDim), !;
	    throw(avoid_var_size_inter(Epsilon, TotalDims))),
	get_dims_from_loops(NowBuilding, BuildDims, BuildInds),
	append(BuildDims, TotalDims, InterDims),
	append(BuildInds, LoopInds, FillInds),
	make_inds_for(TotalDims, _, SourceLoops, NewInds),
	FillRef = arr(TotalPtr, TotalName, FillInds),
	append(BuildInds, NewInds, SrcInds),
	ClearRef = arr(SourcePtr, TotalName, SrcInds),

	add_extra_dependencies(WriteContext, DestPath, OldArgs, Depends),
%	append(SourceLoops, InterPath, InterContext),
	append([SourceLoops, NowBuilding, InterPath], ClearContext),

	(UsingDim == true, !,
	    Setups = OldSetups, /* So, we are just using a number, but we might
	have made inters that we will use elsewhere */
	    Args = [],
	    NewInters = OldInters,
	    SourceContext = [];
	((Functor = at_phase; Functor = make_inter), !,
	    Clearing = [];
	member(Functor-ClearTime,
	       [last-on_reset, in_preceding-this_step(WhatMade)]), !,
	    % clearing will be promoted to chosen step
            Clearing = [make(cleared(TotalName), [ClearTime], ClearContext,
                             Step, [assign(ClearRef, InitVal)])];
	Functor = in_progenitor, % check for null pointer rather than clear
% also good place to check we are in a pop
	    (find_all_comps(ParentId, SubId),
		is_population(ParentId), !;
		throw(misplaced_progenitor_ref(Source))),
	    Exited = [],
            ClearTime = on_reset, % harmless value (I hope)
	    Clearing = [make(cleared(TotalName), [], [], Step, [])];
        Clearing = [make(clearing(TotalName), [this_step(WhatMade)],
			 ClearContext, Step, [assign(ClearRef, InitVal)]),
		    make(cleared(TotalName), [clearing(TotalName)],
			 ReadyContext, Step, [])]),
	(Functor= last, !,
	    /* we can update the saved value as soon as it has been used,
	    but we need to wait for all the goals that might use it...started
	    Setting = [make(increment(TotalName),
			    [Target, increment(Target) | Depends])],
	    but now goes in update phase before compartments so only needs to
	    check if another last(...) has been copied from it */
	    Setting = [make(lastvalue(TotalName),
			    [time, % made_at(InnerTgt, SourceContext),
			     lastvalue(InnerTgt) | Depends],
			    WriteContext, _PostFillL, [IncrAct]),
		       make(TotalName, [cleared(TotalName), time],
			    ClearContext, _PostFillLT, [])];
	 member(Functor-Delays, [in_preceding-[InnerTgt, precvalue(InnerTgt)],
				 in_progenitor-[]]), !,
	 % Step will be set in set_free_phases
	    append(Delays, [ClearTime | Depends], SettingConds),
	    wait_for_submodels(Exited, Access),
	    Setting = [make(precvalue(TotalName), SettingConds,
			    WriteContext, _PostFillP, [IncrAct]),
		       make(TotalName,
			    [cleared(TotalName), this_step(InnerTgt) | Access],
			    ClearContext, _PostFillPT, [])];
	    /* If keep_from_reseting, we can remove time from the increment expression's
	    conditions since we need only do it once even though it changes */
	(Functor = at_phase,
	    (var(Ph), SetTime = Step; SetTime=Ph), !,
	    KeepDeps = [on_step | Depends]; % on_step forces time to be step
	SetTime = Step, 
	    (member(Functor, [count, end]), Units = const_int, !,
	     % do not purge if counting vm or they may not be enumerated
		purge(Depends, OldArgs, KeepDeps);
	    KeepDeps = Depends)),
        (member(Functor, [make_inter, at_phase /*, last, 
			  in_preceding, in_progenitor */]), !,
 	    % commented-out cases handled in other clauses!
	    Setting = [make(TotalName, KeepDeps, WriteContext, SetTime,
			    [IncrAct])];
	Setting = [make(increment(WhatMade), [cleared(TotalName) | KeepDeps],
                       WriteContext, SetTime, [IncrAct]),
                  make(WhatMade, [increment(WhatMade)],
                       ReadyContext, SetTime, [])])),
	% Don't try this at home...
	all(user, setarg, [unify(4), build(OldSetups), unify(SetTime)]),
	append([OldSetups, Clearing, Setting], Setups),
	/* Hopefully the total cannot be used in the loop in which it is
	created because of its different dimensions...be sure to try */
% start of replacement section
	Inter = instance(internal, inter(InterPath, _UseWhere, SourceLoops),
			      UseSource, TotalName, UseContextUnits-InterDims),
	merge_lists([Inter], OldInters, MidInters),
	(TXUnits = UseContextUnits, !;
	  throw(bad_expinter_units(TotalName, TXUnits, UseContextUnits))),
	(var(Payload), !,
	    WhatMade = TotalName,
	    NewInters = MidInters,
	    FinalInter = Inter;
	  Outer = instance(internal, inter(InterPath, _, SourceLoops),
			      UseSource, PayloadName, Units-InterDims),
	    WhatMade = PayloadName,
	    merge_lists([Outer], MidInters, NewInters),
	    FinalInter = Outer),
/* end of replacement section, replaced section follows
	Inter = instance(internal, inter(InterContext, _, SourceLoops),
			      UseSource, TotalName, TXUnits-InterDims),
	    (var(Payload), !,
	    (Functor = make_inter, !,
		select(instance(internal, inter(InterContext, _, SourceLoops),
			      UseSource, TotalName, UseContextUnits-InterDims),
		       OldInters, OtherInters),
		(TXUnits = UseContextUnits, !,
		    NewInters = [Inter | OtherInters];
		    throw(inconsistent_expinter_units(TotalName, TXUnits,
						      UseContextUnits)));
	     NewInters = [Inter | OldInters]),
	    WhatMade = TotalName,
	    FinalInter = Inter;
	Outer = instance(internal, inter(InterContext, _, SourceLoops),
			      UseSource, PayloadName, Units-InterDims),
	    WhatMade = PayloadName,
	    merge_lists([Inter, Outer], OldInters, NewInters),
	    FinalInter = Outer),
*/	refer_inter(FinalInter, CompPath, BuildingArrays,
		    Units, SourceContext, Args, SourceRef));	  

	/* third case: a numerical value. Usable in any context.  */
	decode_number(Source, SubId, Step, SourceRef, Units), !,
	    SourceContext = [],
	    Setups = [],
	    Args = [],
	    NewInters = PrevInters;

	(Source = table_const(1),
	  (Step = dummy ->
            GetSpec = (dialogue><table_data_is(TableData));
           GetSpec = (m_class><SubId has_class_refinement table_data 
                                  of TableData)),
            (GetSpec, !;
		throw(missing_graph_or_table_data(Source, 'data table'))),
	     member(dims=Sizes, TableData),
	     member(bounds=Bounds, TableData),
	     all(inters, derive_dim, [build(Sizes), build(Bounds), unify(Step),
				      build(Types), build(ConstBounds)]),
	    % where bounds is a(x), replace corresponding dim with x
	    member(current=BoundArray, TableData),
	    member(units=OrigUnits, TableData),
	    (member(OrigUnits, [boolean, real, a(_), 1]), !,
	     % leave out a( ) for enum type units to count as ints
	        Units = OrigUnits;
	    Units = int);
	add_zeros(Source, SubId, Step, BoundArray, Types, Units)), !,
	  make_inds_for(Types, ConstBounds, SourceContext, Inds),
	  generate_name(c, array, ArrayName, Used),
	  SourceRef = arr('', ArrayName, Inds),
	  NewInters = [instance(constant, Target, BoundArray, ArrayName,
				  Units-Types) | PrevInters], !,
	  Setups = [],
	  Args = [];

	/* fourth case: expression is a test of the provenance of an
	individual. Arg must be converted to numerical id of channel, and
	source context is dest path because channel_is "individuates". */

	((Source = channel_is(ChannelName), !,
	    (ChannelName = param(arr(_, ChannelVar,_),_, ChanPath, Compat, _),
	        (Step = dummy -> Compat == generator; true);
	    throw(needs_channel_parameter(ChannelName))),
	    nth(ChannelNum, Used, ChannelVar), !,
	    suffix(ChanPath, DestPath),
	    pointer_from(ChanPath, ChannelPtr),
	    SourceRef = (arr(ChannelPtr, channelId, [])==ChannelNum),
	    Units = boolean),
	    /* re-use of population data structures means values can change
	    if creation counts do */
	    Args = [on_reset];
	Source = is_new_instance(_), !,
	    (suffix([sm(_, _, Ptr, vm_loop(_,_,_,_)) | _], DestPath), !,
		SourceRef = is_new_instance(Ptr);
	      SourceRef = (phase<=0)),
	    Units = boolean,
	    Args = [on_step];
	Source = dies_of(ChannelName), !, % parsing if we see that here
	  ChannelName = param(_,_,_, Compat, _),
	  (Compat == destroyer -> Args = [], Units = boolean;
	   throw(needs_loss_parameter(ChannelName)));
	Source =.. [Op, N],
	    name(Op, OpStr),
	    lower(OpStr, LopStr),
	    name(TRef, LopStr),
	    member(TRef, [time, dt, remote_time]), % ind_time removed
	    (Step = dummy -> MaxStep = 7; MaxStep is max(1,Step)),
	    ((N=0; N = ''), TArg = Step;
		% now done in insert_paths so only needed here for parsing
		integer(N), N>=0, N=<MaxStep, TArg = N;
		throw(bad_index_number(N, Op, MaxStep))),
	    (TRef = remote_time, \+ Step = dummy ->
	        DestPath = [sm(DestName, _, DestPtr, _) | _],
		append_atoms(DestName, '_ckRem', TName),
		SourceRef = arr(DestPtr, TName, []);
	    SourceRef =.. [TRef, TArg]),
	    default_tick_is(OrigUnits),
	    remove_physical_units_if_disabled(SubId, OrigUnits, Units), !,
	    Args = [time];
	Source = keep(SourceRef), !,
	    Args = [];
	(Source = place_in(IndN), !,
	    make_inds_for(_, DestBounds, BuildingArrays, DestInds),
	    all(inters, members_of_type, [build(DestBounds), build(DestDims)]);
	 Source = index(IndN), !,
	 (BackSwap = values_from_base(_) -> % jam context swap 
	      UsePath = DestPath;
	  swap_back(DestPath, BackSwap, UsePath, _)),
	    reverse(UsePath, BackDP),
	    all(inters, indices_for,
		[build(BackDP), append(SrcInds, []), append(SrcDims, []),
		append(Origins, [])])),
	(BackSwap = values_from_base(_) ->
	     [DestInds, DestDims] = [SrcInds, SrcDims];
	 all(inters, filter_applicable, [build(SrcInds), build(Origins),
					 unify(DestPath), append(DestInds, [])]),
	 all(inters, filter_applicable, [build(SrcDims), build(Origins),
					 unify(DestPath), append(DestDims, [])])),
	(integer(IndN), !;
	    throw(bad_index_number(IndN, index, 32))),
	    length(DestInds, AvailInds),
	    IndPosn is AvailInds-IndN,
	    (nth0(IndPosn, DestInds, IndRef),
		nth0(IndPosn, DestDims, Units),
		/* (Step = dummy, !,
		    Units = OrigUnits;
		unmake_enum_units(OrigUnits, Units)), */ !;
		throw(index_number_out_of_range(IndN, AvailInds))),
	    (nonvar(IndRef), !;
		/* generate_name(c, loop, LoopName, Used), */
		IndRef = glob(_LoopName, _)),
	    ((Units = boolean; 
                  \+ Units = a(_), m_update><applies_in(SubId, index0, 'Yes')), !,
		SourceRef = IndRef;
	     SourceRef = IndRef+1), % first index is 1 in model, 0 in code
	    Args = []),
	SourceContext = DestPath,
	Setups = [],
	NewInters = PrevInters;    

	/* fifth case: a function. Here, we recurse for all the arguments, then
	group them into those which can be evaluated in the same context. If
	there is more than one group, create intermediate variables to hold the
	results of all subexpressions not accessible in the destination
	context. */

	Source =.. [makearray | WrongLen],
	    length(WrongLen, WrongNum),
	    WrongNum < 2,
	    throw(wrong_no_of_args(Source, built-in, makearray, WrongNum, 2));
	    % do not leave this to general handler because it will complain
	    % if arguments contain place_in(...)
	(Source = makearray(Element,count(Reps)),
	    fail, % hangs if element contains place_in() cos local_loop is vm
	    make_intermediates(Reps, SubId, [dum], DestPath,_, PrevInters,
			       BuildingArrays, Step, Used, _Dun, _MidInters,
			       part_result(Counted, [], _, _DimVal)),
	    get_model_and_loops(Counted, DestPath, SzLoops, _),
	    suffix([LocalLoop], SzLoops), !,
	    NowBuilding = [LocalLoop | BuildingArrays];
	((Source =.. [makearray, Element | Dims];
	     Source = soloarr(Element), Dims=[1]),
	    reverse(Dims, RDims), % dims are in same order as nested makearrays
	    all(inters, decode_makearray_subscripts,
		[build(RDims), unify([SubId, DestPath, PrevInters,
				     BuildingArrays, Step, Used]),
		 append(DimVals, []), append(Duns, [])]),
	    length(BuildingArrays, BDept),
	    create_build_loops(DimVals, Duns, LocalLoops, BDept),
	        append(LocalLoops, BuildingArrays, NowBuilding);
	    (is_list(Source) ->
		 length(Source, DimVal),
		 (DimVal > 1, !; throw(singlet_array(Source, DimVal))),
	         Dun = const_int,
	         Selector=LocalInd,
	         BonusArg = 0;
	     Source = {AnIndex:_,_},
	      enum_type_ref(AnIndex, SubId, quoted, _, DimType, _),
	      (DimType = boolean -> DimName = DimType, RealSelector = LocalInd;
	       a(DimName) = DimType, RealSelector=LocalInd+1),
	       BonusArg = AnIndex-SubId-DimType,
	      (Step = dummy ->
		   DimVal = DimName,
		   Dun = n(DimVal),
	           Selector = LocalInd;
	       get_actual_size(SubId, DimName, bare, [DimVal], _, [Dun]),
	           Selector = RealSelector)),
	       %decode_number(DimType, SubId, Step, DimVal, Dun)),
%		DimSetups = [],
	        make_choose_form(Source, keep(Selector), BonusArg, Element),
	        NowBuilding = BuildingArrays,
		LocalLoops = [set(LocalInd, loop(DimVal, Dun))])),
	    make_intermediates(Element, SubId, Target, DestPath, BackSwap,
			PrevInters, NowBuilding, Step, Used, Units, NewInters,
			part_result(EltContext, Setups, Args, SourceRef)),
%	    append(DimSetups, EltSetups, Setups),
	    get_model_and_loops(EltContext, DestPath, EltLoops, EltBase),
	    append([EltLoops, LocalLoops, EltBase], SourceContext);

/* This should work like current version of statearray(), i.e.,
   generate an inter that should get pruned as an idler in typical use
   cases, thus not need separate signalling of result dimensions --
   but might be different for explicit state arrays

	    Source = tweakarray(Element, Dim, Indx), !,
	    make_intermediates(Indx, SubId, Target, DestPath, BackSwap,
			PrevInters, BuildingArrays, Step, Used, Int, MidInters,
			part_result(IContext, ISetups, IArgs, IndxRef)),
	    make_intermediates(Element, SubId, Target, DestPath, BackSwap,
			MidInters, BuildingArrays, Step,
			Used, Units, NewInters,
			part_result(AContext, ASetups, AArgs, SourceRef)),
	    combine_contexts(IContext, AContext, DestPath, SourceContext),
	    TgtDims = [dest_index(IndxRef,Dim)],
	    append(ASetups, ISetups, Setups),
	    add_extra_dependencies(IContext, DestPath, IndxRef, IArgs, IWaits),
	    append(AArgs, IWaits, Args);
	    
Original version that put a separate initialization instruction in step 0
	Source = statearray(Element, Dim, Indx, Init), !,
	    make_intermediates(Init, SubId, Target, DestPath, BackSwap,
		    PrevInters, BuildingArrays, Step, Used, Int, MidInters,
		    part_result(IContext, ISetups, IArgs, InitRef)),
	    pointer_from(DestPath, DestPtr),
	    ILoop = set(_, loop(Dim, _)),
	    combine_contexts(IContext, [ILoop | DestPath], DestPath, IDContext),
	    get_dims_from_loops([ILoop], _, IInds),
	    Target = [TopTgt],	% should only work if single
	    DoInit = make(init(TopTgt), IArgs, IDContext, 0,
			  [assign(arr(DestPtr, TopTgt, IInds), InitRef)]),
	    make_intermediates(tweakarray(Element, Dim, Indx), SubId, Target,
			   DestPath, BackSwap, MidInters, BuildingArrays, Step,
			   Used, Units, NewInters,
			   part_result(SourceContext, TgtDims, ASetups, AArgs,
				       SourceRef)),
	    append([DoInit | ASetups], ISetups, Setups),
	    append([init(TopTgt) | AArgs], IArgs, Args);

New version that creates an inter with a special super-instruction
        Source = statearray(Action, Single, Multi), !,
	    % get stuff to make all values
	    make_intermediates(Multi, SubId, Target, DestPath, BackSwap,
		    PrevInters, BuildingArrays, Step, Used, MUnits, MInters,
		    part_result(MContext, MSetups, MArgs, MRef)),
	    % MContext will have a possibly-submodel loop

Now one that uses a special conditional level */
        Source = statearray(Action, Single, Multi), !,
	    generate_name(prolog, state, InterRef, Used),
	    make_intermediates(make_inter(Multi, InterRef),
			       SubId, Target, DestPath, BackSwap,
		    PrevInters, BuildingArrays, Step, Used, _U, MidInters,
		    part_result(SourceContext, FullSetups, Args, SourceRef)),
	    member(AuntSally, MidInters),
	    AuntSally = instance(internal, _, InterRef, InterEfct, _-[Size|_]),
	    make_intermediates(Action, SubId, Target, DestPath, BackSwap,
		    MidInters, BuildingArrays, Step, Used, AUnits, LateInters,
		    part_result(AContext, ASetups, AArgs, ARef)),
	    get_model_and_loops(AContext, DestPath, [], _),
	    
	    all(inters, add_condition_to_context,
		[build(FullSetups),
		 unify([AContext, [poked(InterEfct) | AArgs], ARef==0]),
		 build(CondSetups)]),
	    make_intermediates(Single, SubId, Target, DestPath, BackSwap,
			LateInters, BuildingArrays, Step,
			Used, SUnits, NewInters,
			part_result(SContext, SSetups, SArgs, SRef)),
	    pointer_from(DestPath, Ptr),
	    PartSetups = [make(poked(InterEfct), SArgs, SContext, Step,
			       [assign(arr(Ptr, InterEfct, [ARef]), CSRef)]) | SSetups],
	    value(Any),
	    try_units(Any, [Any, Any], [AUnits, SUnits], Units, Conv),
	    apply_scale_factor(Conv, SRef, CSRef),
	    all(inters, add_condition_to_context,
		[build(PartSetups), unify([SContext, AArgs,
					   ARef>0 and ARef<=Size]),
		 build(NotCondSetups)]),
	    append([ASetups, CondSetups, NotCondSetups], Setups);
	    
        Source =.. [element, Array | Indxs], !,
	    length(Indxs, Count),
	    make_subexps(Indxs, SubId, Target, DestPath, BackSwap,
			PrevInters, BuildingArrays, Step, Used, Ints, MidInters,
			_F, [], IContext, ISetups, IArgs, IndxRefs),
	    make_intermediates(Array, SubId, Target, DestPath, BackSwap,
			MidInters, BuildingArrays, Step, Used,Units, NewInters,
			part_result(AContext, ASetups, AArgs, SourceRef)),
	    get_model_and_loops(IContext, DestPath, ILoops, IBase),
	    get_model_and_loops(AContext, DestPath, ALoops, ABase),
	    % for now, do not allow vm models except on their own
 	    ((break_at_last_loop(ALoops, TailLoops, [PickedLevel], ItemLoops),
	         PickedLevel = sm(N, UP, DP, VMForm),
	         (VMForm = vm_loop(_, XpectTypes,_,_),
		     LN = N,
		     (length(XpectTypes, Count), !;
		       length(XpectTypes, ArgsReqd),
		       throw(wrong_no_of_args(Source, built-in, element,
					      Count, ArgsReqd))),
		  % will not be picked up at parse time as no vm indices given
		     PtrInit = [sm(N, UP, DP, vm_loop(start_only, _,_,_))];
		  VMForm = nbrs,
		     contains(Grid, SubId),
		     m_update><ready_type(Grid, GType),
		     member(GType-XpectTypes, [rect_grid(R,C)-[a(rect_nbr)],
					      hex_grid(R,C)-[a(hex_nbr)]]),
		     LN = nbrs,
		     PtrInit = []),
	         RetrieveLoops = [sm(N, UP, DP,
				     vm_retrieve(LN, Count, IntIndxRefs))],
	         append([TailLoops, RetrieveLoops, ItemLoops], EltLoops);
	     select_loops_from(ALoops, IntIndxRefs, Limits, EltLoops),
	         length(Limits, Count),
	         PtrInit = [],
	         all(inters, type_ind, [build(Limits), build(XpectTypes)])),
	       m_update><applies_in(SubId, index0, I0),
	       m_update><applies_in(SubId, eqn_units, NoReals),
	       all(inters, match_index_units,
		   [build(XpectTypes), build(IndxRefs), build(Ints),
		    build(IntIndxRefs), unify([Step, I0, NoReals, Array])]);
	     throw(only_works_on_array(element, Array))),
	    
	    append(ASetups, ISetups, Setups),
	    add_extra_dependencies(AContext, DestPath, AArgs, AWaits),
	    add_extra_dependencies(IContext, DestPath, IArgs, IWaits),
	    append(AWaits, IWaits, Args),
	    longest_path([ABase, IBase], EltBase),
 	    (special_combine_paths(EltLoops, ILoops, [], ResultLoops), !;
		throw(cannot_combine_argument_dimensions(Source))),
 	    append([ResultLoops, PtrInit, EltBase], SourceContext);
	
	Source = (Param=SubExp,Rest), !,
	    (Param = param(arr(_, Ref, _), UseUnit, LoopSlot,_,_), !;
		/* parsing */
	    Param = Ref,
%		member(instance(internal, inter(_,_, Loops), Param,_, _-Dims),
%		       PrevInters),
		(Ref = trigger_magnitude(''), !,
		 units_for_trigger_mag(SubId, _RefUnits-RefDimTypes),
		 all(ame_gen, enum_type_ref, [build(RefDimTypes), unify(SubId),
					      build(RefDims), build(Nm),
					      build(_)]);
		    % no need to raise error if t_m not used in eqn
		  m_update><get_solo_list_depth(Ref, DimExp),
		    m_update><analyze_array(DimExp, any, RefDims)),
		make_inds_for(RefDims, Nm, Loops, _),
		append(Loops, BuildingArrays, Access),
		get_dims_from_loops(Access, Dims, _)), /* building code */
	    copy_term(DestPath, DPCopy),
	    InitInters = [instance(internal, inter(DPCopy, _, Loops),
				   Ref,_, _-Dims)
			 | PrevInters],
	    make_intermediates(make_inter(SubExp, Ref), SubId, Target, 
			DestPath, BackSwap, InitInters, BuildingArrays, 
			Step, Used, DefUnit, MidInters,
			part_result(XIContext, SubSetups, _,_)),
	    get_model_and_loops(XIContext, DestPath, XILoops,_),
	    (suffix(XILoops, LoopSlot), !;
	     get_dims_from_loops(XILoops, XIDims, _),
	     get_dims_from_loops(LoopSlot, SlotDims, _),
	     throw(wrong_param_type(Ref, XIDims, SlotDims, dimensions))),
	    /* If we know what the parameter units are by now, use them */
	    (nonvar(UseUnit), !;
		promote_unit(DefUnit, UseUnit),
	      \+ member(UseUnit, [const_int, const_ratio])),
		% variables cannot have constant units even if constant
	    make_intermediates(Rest, SubId, Target, 
			DestPath, BackSwap, MidInters, BuildingArrays, 
			Step, Used, Units, NewInters,
			part_result(SourceContext, ExSetups, Args, SourceRef)),
	    all(inters, prevent_inappropriate_reuse, [build(NewInters)]),
				% in case they use param
	    (promote_arg(DefUnit, UseUnit,_FType,_Conv);
		% not sure how to make this happen
		throw(wrong_param_type(Param, DefUnit, UseUnit, units))),!,
	    append(SubSetups, ExSetups, Setups);	  

	Source = flatten(SubExp),
	    make_intermediates(SubExp, SubId, Target, 
			DestPath, BackSwap, PrevInters, BuildingArrays, 
			Step, Used, Units, NewInters,
			part_result(Context, Setups, Args, SourceRef)), !,
% get_model_and_loops? Currently wraps bits of DestPath!
	    get_model_and_loops(Context, DestPath, FlatLoops, FlatBase),
	    (append(ArrayPayload, Grouped, FlatLoops),
	     Grouped = [sm(_,_,_, vm_loop(_,_,_,_)) | _],
	     append(ArrayPayload, [Grouped | FlatBase], SourceContext);
	    throw(no_list_to_flatten(SubExp)));

	member(Source-NextBuilding,
	       [macro_instance(SubExp, BuildingArrays)-BuildingArrays,
		macro_parameter(SubExp, Load)-Load]), !,
	make_intermediates(SubExp, SubId, Target, 
			       DestPath, BackSwap, PrevInters, NextBuilding, 
			       Step, Used, Units, NewInters,
			       part_result(SourceContext, Setups, Args, SourceRef));
	Source = ready(ToDoFirst), % keep deps but return TRUE
	    replace_subexps(ToDoFirst, inters, just_inputs, Args, _,_,_),
	    length(Args, _L), !,
	    Units = int,
	    NewInters = [],
	    SourceContext = [],
	    Setups = [],
	    SourceRef = 1;

	Source = trigger_magnitude(''),
	Step = dummy, !, % is always explicit inter when building code
	    units_for_trigger_mag(SubId, Units-Dims),
	    NewInters = [],
	    make_inds_for(Dims, _, SourceContext, _),
	    Setups = [],
	    SourceRef = 1;

	Source =.. [Op | ArgListForm], % was \+ atom(Source)
	    (individuates_instances(PrevInters, Source, _, _), !,
		FunctionContext = DestPath;
	    FunctionContext = []),

/*
	    Can't see what this next bit was for; what has randomness got to
	    do with on_reset? a_x_d adds time to conds of all changeables anyway

	    (random(_, Source, _,_), !,
		Args = [on_reset | UseArgs];
	    Args = UseArgs),

	    replace_subexps(Source, inters, change_constituent,
			    switch(Source, none, none),
			    top_down, Components, SourceRef), */
            append(_, [TopTgt], Target),
	    nth(GraphId, Used, TopTgt), !,
	    
	    ( /* list: not needed, add_zeros and make_choose_form should handle
	      Source = [_ | _], !,
		length(Source, Enums),
		RUnits = any,
		list_of(RUnits, Enums, Arg_template),
		    % need type for bool/int
		SourceList = Source,
		ValRef = ResultList;
	    Source = (Test?True><False), !,
		SourceList = [Test, True, False],
		RUnits = any,
	        Arg_template = [boolean, RUnits, RUnits],
		ResultList = [RTest, RTrue, RFalse],
		ValRef = (RTest?RTrue><RFalse); */
	    Source = graph(Param), \+ Param = '',
		(\+ Step = dummy;
		dialogue><graph_data_is(_);
		    throw(missing_graph_or_table_data(Source, 'sketch graph'))),
		SourceList = [Param],
		RUnits = 1,
		Arg_template = [1],
		ResultList = [RVal],
		ValRef = graph(GraphId, RVal);
	    Source = stop(ExcpCode), % need to insert line ID
		SourceList = [ExcpCode],
		Arg_template = [int],
		ResultList = [RVal],
		RUnits = int,
		ValRef = stop_on_id(GraphId, RVal);
	    Source = stage_incr(Diffs, Step, Change, Key, MinB, MaxB),
				% same again
		SourceList = [Diffs, Change],
		Arg_template = [diffs, real],
		ResultList = [RDiffs, RChange],
		RUnits = real,
		ValRef = stage_incr(RDiffs, Step, RChange,
				     Key, MinB, MaxB, GraphId);
	    Source = check_limit(ActEqn, Lower, Upper, Flags, Step, Diffs),
		SourceList = [ActEqn, Diffs],
		Arg_template = [real, evt_diffs],
		ResultList = [RActEqn, RDiffs],
		RUnits = int,
		ValRef = check_limit(RActEqn, Lower, Upper, Flags, GraphId,
				     Step, RDiffs);
	    Source =.. [after | _],
	        get_host(SubId, VisId),
		\+ VisId is_of_sort discrete,
		throw('after_for_continuous');
	    % Source =.. [Op | ArgListForm], (done)
		(ArgListForm = [''], !, ArgList = [];
		    ArgList = ArgListForm),
		length(ArgList, Arity),
		SourceList = ArgList,
		length(Arg_template, Arity),
		length(ResultList, Arity),
		ValRef =.. [Op | ResultList],
		((length(ArgTpts, Arity); WrongArity = 1),
		    fragment_expansion(Categ, FragFile, Op, FragOut, ArgTpts),
		    (WrongArity = 0;
			length(ArgTpts, FnArity),
			throw(wrong_no_of_args(Source, Categ, Op, Arity, FnArity))), !,
				% (fragment-defined function:),
		    m_update><make_blind_level(SubId, Step, FragFile, RefNode),
		    (Step = dummy -> true;
		     query(new_frag_defn(Op), info,execution,[ok],_));
		  true)),
	    (\+ RefNode = SubId; RefNode = SubId), % = in other cases
	    make_subexps(SourceList, RefNode, Target, DestPath,
	                 BackSwap, PrevInters, BuildingArrays, Step,
			 Used, UnitList, NewInters,
			 ArgTpts, FunctionContext, ExecContext,
			 Setups, CompArgs, ResultList),
	    (changeable(_, Op, _, _) -> SubArgs = [time | CompArgs];
	     SubArgs = CompArgs),
	    (nonvar(FragOut), !, % fragment-defined function: parsing, since
		% these are replaced in instantiation during code build
		SourceRef = FragOut, % placeholder
		with_capt(OutNode, [sm(_,_,_,_) | SmLoops], RefNode, FragOut),
	        m_update><get_av_pair(OutNode, 0, units, OutArrSpec),
	        m_update><analyze_array(OutArrSpec, Units, OutDims),
	        make_inds_for(OutDims, _, OutLoops, _),
	        get_model_and_loops(ExecContext, DestPath, ExecLoops, ExecBase),
		append(ExecLoops, BuildingArrays, FragLoops),
		get_dims_from_loops(FragLoops, ExecDims, _),
		m_update><add_parameter(RefNode, 0, multiplication_spec,
					  [count=ExecDims]),
		append([ExecLoops, OutLoops, SmLoops, ExecBase], SourceContext);
	      SourceContext = ExecContext,
	        (ValRef =.. [Op, _, _],
		member(Op, [*, /]),
		    \+ (member(MathWouldBeSilly, UnitList),
			   inherently_bound(MathWouldBeSilly)),
		    (member(any, UnitList),
			Units = any;
		      select(One, UnitList, [Other]), % == permutation
		      \+ promote_unit(One, 1),
		      % succeeds only if unitless, or matches any units
			(promote_unit(Other, 1),
			    (UnitList == [Other, One], Op = (/),
				Units = 1/One;
				Units = One),
			    SourceRef = ValRef;
			  TattyUnits =.. [Op | UnitList],
			    sort_units(TattyUnits, Units, ConvFactor),
			    SourceRef = ConvFactor*ValRef)), !;
		ValRef = Arg1++Arg2,
		    /* Used for compartment increments -- no need to parse
		    these, and conversion is done during instantiation (since
		    it happens whether or not unit checking is on) so result
		    units are simply those of 1st arg */
		    UnitList = [Units, _IncUnits],
		    SourceRef = Arg1+Arg2;
		(ValRef = Log^Exp,
		 (Exp == 1 -> throw(null_exponentiation(Source)); true),
		        UnitList = [Base, ExpU],
		        promote_unit(ExpU, const_ratio);
		 ValRef = sqrt(Log),
		        UnitList = [Base],
		        Exp = 1/2),
		    \+ Base = 1,
		    get_conversion(1, Base, Base, _),
		    (Exp = N/D, !,
			raise_units(Base, N, Mid),
			extract_units_root(Mid, D, Units, Conv),
			SourceRef = (Conv*Log)^Exp;
		    raise_units(Base, Exp, Units),
			SourceRef = ValRef);
		 (ValRef = sofar(SourceRef);
		     ValRef = as_it_comes(SourceRef);
		     ValRef = default(_), SourceRef = 0),
		    UnitList = [Units];
		 (nonvar(RUnits),
		     SourceRef = ValRef,
		     Units = RUnits;
		  var(RUnits),
		     fn_or_op(Op, MxOp, OrigRUnits, OrigTemplate),
		     all(inters, remove_physical_units_if_disabled,
			 [unify(SubId), build([OrigRUnits | OrigTemplate]),
			  build([RUnits | Arg_template])]),
		    /* first, check my units are right... */
	            retractall(trying_units(_,_)),
	            assert(trying_units(Op, Arg_template)),
		    try_units(RUnits, Arg_template, UnitList, Units, Scales),
		    all(inters, apply_scale_factor,
			[build(Scales), build(ResultList), build(ScaledRs)]),
		    SourceRef =.. [MxOp | ScaledRs]);
		 % complain about last set of units tried, = most general?
	         retract(trying_units(Op, Arg_template)),
		    throw(mismatched_units(Op, Source,
					   UnitList, Arg_template));
		 fn_or_op(Op, _, RUnits, WrongLen),
		    length(WrongLen, FnArity),
		    throw(wrong_no_of_args(Source, built-in, Op, Arity, FnArity));
		 macro_expansion(Orig, (Tplt --> _Defn)),
		    Tplt =.. [Op | WrongLen],
		    length(WrongLen, FnArity),
		    throw(wrong_no_of_args(Source, Orig, Op, Arity, FnArity));
		 m_class><SubId has_class_refinement uses_local_fns of UserFns,
		    member(Op/Arity, UserFns),
		    throw(lost_user_defined_fn(Source, Op, Arity));
		 throw(no_such_function(Source, Op)))),
	    (Source = sofar(_), !,
	     % (member(Level, DestPath), loops(Level) -> Wrapper = later;
	     %  Wrapper = this_step),
	     % another botch to get round need to exit submodel to change step
	     % size -- a need that no longer exists.
	        Wrapper = later,
		all(inters, dissociate,
		    [unify(Wrapper), build(SubArgs), build(Args)]);
	    Source = as_it_comes(_), !,
	        Args = []; 
	    Args = SubArgs);
	throw(undecipherable_operand(Source, SubId)).

cumulative(Source, Epsilon, InitVal, IncrOp, W, M) :-
    Source =.. [Op, Arg],
    member([Op, InitVal, IncrOp], [[sum, 0, +], [product, 1,*], [least, M, min],
				   [greatest, W, max], [any, 0, '||'],
				   [all, 1, '&&']]),
    (fail, cumulative(Arg, Epsilon, InitVal, IncrOp, W, M), !;
% combining levels not yet working due to result dims
     Epsilon = Arg).
    
	   
select_loops_from(ALoops, [], [], ALoops).
select_loops_from(ALoops, [IntIndxRef | MoreIIRs], [Limit | MoreLs],
		  LeftLoops) :-
	break_at_last_loop(ALoops, TailLoops, [set(IntIndxRef, loop(Limit,_))],
			   ItemLoops),
	select_loops_from(TailLoops, MoreIIRs, MoreLs, HeadLoops),
	append(HeadLoops, ItemLoops, LeftLoops).
/*
with_capt_recurse(Found, Loops, Sm, Capt) :-
	caption_for(Sm, Capt), !,
	    Found = Sm,
	    Loops = [];
	  find_all_comps(Sm, Inside),
	    with_capt(Found, SubLoops, Inside, Capt),
	    get_node_size(Sm, Dims),
	    instance><path_section_for(Sm, _, Dims, Level, _,_),
	    append(SubLoops, Level, Loops).

with_capt only looks in the submodel immediately below, which means that the
I/O nodes of a fragment function have to be at the top level. Otherwise it may
get confused by another instance of the same fragment inside the current one
*/
with_capt(Found, Loops, Sm, Capt) :-
	    find_all_comps(Sm, Found),
	    caption_for(Found, Capt),
	    get_node_size(Sm, Dims),
	    instance><path_section_for(Sm, _, Dims, Loops, _,_).

decode_number(Source, SubId, Step, SourceRef, Units) :-
	(Source = row_count(''), SourceRef = R;
	 Source = column_count(''), SourceRef = C), !,
	  (contains(RectId, SubId),
	   m_update><ready_type(RectId, RType),
	   member(RType, [rect_grid(R, C), hex_grid(R, C)]),
	   Units = const_int;
	  throw(not_in_grid(Source)));
	get_actual_size(SubId, Source, quoted, SrcNums, SrcTypes, SrcUnits),
	(SrcNums = [SrcNum], SrcTypes = [SrcType], SrcUnits = [SrcUnit], !;
	  throw(not_single_fixed_dimension(Source, SrcNums))),
	(member(Source, [0, 0.0]), 
	        m_update><applies_in(SubId, eqn_units, 'Yes') -> 
	     GenUnits = real; GenUnits = SrcUnit),
	% allow value of 0 to match any physical unit (still int if disabled)
	remove_physical_units_if_disabled(SubId, GenUnits, Units),
	(Step = dummy, !,
	    (Units = n(SourceRef), !; % enum type dims of makearray etc
	    SourceRef = SrcType);
	 %unmake_enum_units(OrigUnits, Units),
	    SourceRef = SrcNum).

remove_physical_units_if_disabled(SubId, SrcUnits, Units) :-
	(m_update><applies_in(SubId, eqn_units, 'No'),
	    nonvar(SrcUnits),
	    get_conversion(_, SrcUnits, SrcUnits, _), !,
	    Units = 1;
	standard_name(SrcUnits, Units)).

match_index_units(XpectType, IndxRef, Int, IntIndxRef, [Step, I0, NeedInt, Array]) :-
	(NeedType = XpectType;
            % bodge: if building code, bounds have been made integer, so
	    % accept boolean or ET as index
	  \+ Step = dummy, member(NeedType, [boolean, a(_ET)]);
	    % but if next disjunction fails in both these cases...
	    throw(needs_index_of_type(element, Array, XpectType,
				      IndxRef, Int))),
	((promote_unit(Int, NeedType);
		% special case -- count or name of ET can refer to last elt
	      Int = n(AnET), NeedType = a(AnET)),
		TryIndxRef = IndxRef;
	     promote_unit(Int, int),
		promote_unit(NeedType, int),
		TryIndxRef = IndxRef;
	     NeedInt = 'No', promote_unit(Int, 1), % succeeds only if unitless
		promote_unit(NeedType, 1),
		TryIndxRef = simile_int(IndxRef)), !,% for legacy cases
	(((NeedType = boolean; \+ NeedType = a(_), I0 = 'Yes'),
		% first index is 1 in model, 0 in code
	        UseIndxRef = TryIndxRef;
	      UseIndxRef+1 = TryIndxRef;
	      UseIndxRef = TryIndxRef-1),
	  member(IntIndxRef, [UseIndxRef, glob(_, UseIndxRef)]));
	    % only reason this might fail is if taking element of a made array;
	    % too awkward to fix so just say do not be silly
	throw(redundant_array(Array)).

	    /*
unmake_enum_units(SrcUnits, Units) :-
	SrcUnits = n(Type),
	    \+ Type = boolean,
	    Units = const_int;
	SrcUnits = a(_),
	    Units = int;
	Units = SrcUnits.
*/
inherently_bound(Units) :-
	member(Units, [boolean, a(_)]).

raise_units(Base, Num, Units) :-
	Num = 0, Units = 1;
	(Num < 0, Next is Num+1, Do = (/);
	    Num > 0, Next is Num-1, Do = (*)),
	raise_units(Base, Next, Mid),
	Units =.. [Do, Mid, Base].

apply_scale_factor(1, Val, Val) :- !.
apply_scale_factor(Factor, Val, Factor*Val).
% no need for cleverness, this will just go in the code...there are limits tho

derive_dim(Size, EG, Step, Type, Dim) :-
    EG = a(ETName),
      Dim = n(ETName),
      (Step = dummy -> Type = ETName; Type = Size);
    Dim = Size,
      Type = Size.

members_of_type(Dun, IndxUnits) :-
	Dun = n(Type),
	 (Type = boolean, IndxUnits = boolean;
	  IndxUnits = a(Type)), !;
	 IndxUnits = int.

fn_or_op(Op, MxOp, RUnits, AUnits) :-
    var(Op), MxOp = Op, !;
    lower_if_needed(Op, MxOp),
	% explicitly define search order
	member(Local, [true, false]),
	(function(Origin, MxOp, RUnits, AUnits);
	builtin(Origin, MxOp, RUnits, AUnits);
	Origin = op, operator(MxOp, RUnits, AUnits)),
	(Origin = 'Local' -> Local; \+ Local).

lower_if_needed(Op, MxOp) :-
    MxOp = Op;
    name(Op, OpStr), lower(OpStr, MxOpStr), \+ MxOpStr = OpStr,
    name(MxOp, MxOpStr).

units_for_trigger_mag(Fn, MagUnits) :-
    (setof(EvtUnit, units_for_evt_antecedents(Fn, EvtUnit), EvtUnits), !;
	    caption_for(Fn, Capt),
	    throw(trigger_units_undefined(Capt))),
	% check dimensions the same
	all(m_update, analyze_array,
	    [build(EvtUnits), build(EvtBases), build(EvtDimses)]),
	all(user, prefix, [build(EvtDimses), unify(EvtDims)]),
	length(EvtDims, _ResLen),
	% limit mag dims to those of event
	
%	(m_class><Fn has_class_refinement units of Mu,
% this is total bollocks, the units of the current comp have nothing to do with it
%	    m_update><analyze_array(Mu, _, Ct),
%	    length(Ct, TrigMax);
%	 TrigMax = 0),
%	ResLen is min(EDLen, TrigMax),
	suffix(TDims, EvtDims), \+ member(var, TDims),
	all(inters, use_int_for_boolean, [build(EvtBases), build(UseEvtBases)]),
	length(EvtBases, NEvts),
	(value(Any),
	list_of(Any, NEvts, Anies),
	try_units(Any, Anies, UseEvtBases, MagBase, _Convs), !;
	    caption_for(Fn, Capt),
	    throw(mixed_trigger_units(Capt, EvtUnits))),
	% (MagBase = boolean -> ReferMagBase = int; ReferMagBase = MagBase),
	MagUnits = MagBase-TDims. % triggers now summed or howmanytrued

use_int_for_boolean(B, I) :-
    member((B,I), [(boolean, int), (U,U)]), !.

units_for_evt_antecedents(Fn, EvtUnit) :-
	contains(Evt, Fn), % in case input for frag-defined fn,
	find_type(Evt, function),
	m_update><get_all_links(Evt, discrete, _, input_link(_,_,_,_, RawU)),
        remove_physical_units_if_disabled(Fn, RawU, EvtUnit).

dissociate(Wrapper, made_at(Arg, Level), made_at(NewArg, Level)) :-
        % keep made_at(...) or primes does not work
    	nonvar(Arg), Arg =.. [Wrapper, _Cond],
    	NewArg = Arg;	% in case sofars/samesteps are nested
	NewArg =.. [Wrapper, Arg].
dissociate(_Wrapper, Arg, Arg) :-
	Arg = enumerate(_Parent). % need this even if not waiting for source
	
refer_inter(instance(internal, inter(SourcePath, _, ParamLoops), Source, Name,
		     Units-Dims),
	    DestPath, BuildLoops, Units, SourceContext, Args, SourceRef) :-
%	(Source = in_preceding(_) ->
%	    trim_one_multi_instance(OrigPath, InterPath);
%	  InterPath = OrigPath),
	(Source = last(_), !,
	    Args = [Name]; /* bit of a hack...since
	we use the total from the previous time step we don't need to
	worry about accessing elements that haven't yet been set, and not
	using made_at(...) should prevent it being removed as an idler */
	 member(Source-Delay-Xfer, [in_preceding(_)-this_loop-[],
	 % preceding value must be created in same loop in which it is used
			       in_progenitor(_)-this_loop-[_]]), !,
	 % progenitor value can be set in next loop because cannot create
	 % offspring in same step as parent -- access before setting
	    DelayCond =.. [Delay, precvalue(Name)],
	    append(Xfer, BasePath, DestPath),
	    % lower made_at() a level to signify that because progenitors are
	    % always made first we might as well be looking in the parent
	    Args = [made_at(cleared(Name), SourceContext),
 				% array must be cleared before first use
		    made_at(DelayCond, BasePath)];
	    Args = [made_at(Name, SourceContext)]),
	(Source = in_progenitor(_),
	    SourcePath = [sm(BitOfAHack, _,_,_) | _],
	    atom(BitOfAHack), !, % undefined and irrelevant when parsing
	    append_atoms(BitOfAHack, progen, SourcePtr),
	    SourceRef = choose(nonnull(arr('', SourcePtr, [])),
			       arr(SourcePtr, Name, IntInds), 0);
	  pointer_from(SourcePath, SourcePtr),
	    SourceRef = arr(SourcePtr, Name, IntInds)),
	make_inds_for(Dims, _, IntLoops, IntInds),
	copy_term(ParamLoops, SourceLoops),
	/* order of parts exchanged simply cos it made it work */
	append(SourceLoops, SpareLoops, IntLoops),
	suffix(SpareLoops, BuildLoops),
	append(SourceLoops, SourcePath, SourceContext).
/*
prevent_inappropriate_reuse(Explicit, instance(Type, I, Replaces, Name, Dims),
			    instance(Type, I, NewReplaces, Name, Dims)) :-
	replace_subexps(Replaces, inters, swap_vars, switch(Explicit, gone),
			top_down, [_Swap1 | _], _), !,
	NewReplaces = 'n/a';
	NewReplaces = Replaces.
*/
prevent_inappropriate_reuse(instance(_, ISpec, _,_,_)) :-
	ISpec = inter(_, UseWhere, _),
	length(UseWhere, _L), !; true.

keep_name_in_context(TgtLangName, instance(_, ISpec, _,_,_)) :-
	ISpec = inter(_, UseWhere, _),
	member(TgtLangName, UseWhere), !; true.

trim_one_multi_instance(DestPath, InterPath) :-
	suffix([MultiInst | DestTail], DestPath),
	indices_for(MultiInst, [_Some | _], _, _), !,
	get_model(DestTail, InterPath);
	throw(no_preceding_instance).

swap_vars(switch(Take, Add), Tgt, Add, 0) :-
	nonvar(Tgt), Tgt = Take.

/* Adjusted 24/11/07 so it succeeds with unchanged context if the swap cannot
be matched */
swap_back(BaseContext, BackSwap, Context, MadeDim) :-
	nonvar(BackSwap),
	    BackSwap = path_substitution(Base, Assoc, Link),
	    append(Base, Top, BasePath),
	    append(Tail, BasePath, BaseContext),
	    append([Tail, Assoc, Top], Context),
	    (m_update><is_exclusive_role(Link);
		MadeDim = new_dim), !;
	Context = BaseContext.

try_units(Result, Want, Get, Out, Conv) :-	
	all(inters, promote_arg,
	    [build(Get), build(Want), unify(In), build(Conv)]),
	physical_if_defined(Result, In, Out).

physical_if_defined(Result, In, Out) :-
	(Result = real,
	    (nonvar(In), Out = In;
	    Out = 1), !;
	Out = Result). 

promote_arg(Lo, Hi, Phys, Conv) :-
    var(Lo), ((promote_unit(Hi, 1); get_conversion(1, Hi, Hi, 1)) ->
		  Phys = Lo;
	      Hi = Lo), !, Conv = 1;
	promote_unit(Lo, Tpt),
	(Lo = any; % match to any physical unit
	    %Tpt = real, Med = 1; forces result dimensionless --
				% might need to be backtracked, but all() cuts
	    Med = Tpt),
	(Hi = real,
	    (Phys = Med; \+ Phys = Med),
	    (var(Phys), Conv = 1; % only anies so far
	      get_conversion(1, Med, Phys, Conv)), !;
	Hi = Med, Conv = 1).
	
promote_unit(Lo, Hi) :-
	Lo = Hi;
	uses_as(Lo, Med),
	promote_unit(Med, Hi).

uses_as(any, Type) :-
	member(Type, [boolean, a(_ET0), n(_ET1), uint64_t, real]).
uses_as(boolean, cond_spec).
/* above was commented out, but seems to belong
-- probably so as not to allow cond_specs to use outside conditions
if taking out again fix spread_dims as well as eqn checking */
uses_as(n(_ET), const_int).
uses_as(const_int, int).
uses_as(const_int, const_ratio).
uses_as(const_ratio, 1).
uses_as(int, 1).
uses_as(real, const_int).

/* this one interprets the unit specs in fragment names (more later?) */
describes_unit(Spec, Actual) :-
	Spec = all;
	promote_unit(Actual, Fits),
	(Spec = Fits;
	  Spec = ordinal,
	    member(Fits, [boolean, a(_ET0), n(_ET1), int])).

/* Operators and functions. These should be applied in a way that allows
an integer to be treated as a real -- if an arg is real, so is result

Note that most of these correspond to math functions provided by the
target language. However, some are implemented in the equation parser
-- they appear in this list anyway so that (a) they are listed in the
eqn dialogue box and (b) if the user enters them with the wrong number
of arguments they will be told so. Hopefully their correct use will be
caught by the parser before this list is checked so they will not be
put into the target program. */

:- dynamic(function/4).
:- dynamic(sample/1).

/* These are implemented by the parser. Note the units are descriptive since
they should never actually be used to parse anything. */

builtin('List handling', sum, numeric, [array_or_list_of_numerics]).
builtin('List handling', product, numeric, [array_or_list_of_numerics]).
builtin('List handling', count, int, [array_or_list_of_any]).
builtin('List handling', any, boolean, [array_or_list_of_boolean]).
builtin('List handling', all, boolean, [array_or_list_of_boolean]).
builtin('Model properties', index, boolean, [int_or_enum_type_const]).
builtin('Model properties', channel_is, boolean, [channel]).
builtin('Model properties', dt, real, [const_int_or_none]).
builtin('Model properties', time, real, [const_int_or_none]).
builtin('Model properties', remote_time, real, [const_int_or_none]).
builtin('Model properties', at_phase, any, [any]).
builtin('Model properties', at_phase, any, [int, any]).
builtin('Model properties', default, any, [any]).
%builtin('Model properties', init_time, real, []).
builtin('Model properties', stop, int, [int]).
/* legacy versions from before we had empty arg lists */
%builtin('Model properties', time, real, [const_int]).
%builtin('Model properties', init_time, real, [const_int]).
builtin('Model properties', parent, int, [dummy_int]).

builtin('Model properties', last, any, [any]).
builtin('Model properties', in_preceding, any, [any]).
builtin('Model properties', in_progenitor, any, [any]).
builtin('Model properties', prev, given_units, [const_int]).
builtin('Model properties', trigger_magnitude, given_units, [none]).
builtin('Model properties', ready, int, [any]).
builtin('Model properties', is_new_instance, boolean, [none]).
builtin('List handling', makearray, array_of_any, [any, const_int]).
builtin('List handling', place_in, int, [const_int]).
builtin('List handling', tweakarray, array_of_any, [any, const_int, int]).
builtin('List handling', statearray, array_of_any, [int, any, array_of_any]).
builtin('List handling', element, any, [array_of_any, int, '...']).
builtin('List handling', flatten, list_of_any, [nested_list_of_any]).
builtin('Model properties', size, int, [submodel_name]).
builtin('Model properties', size, int, [submodel_name, const_int]).
builtin('Model properties', at_posn, int, [compartment_name]).
builtin('List handling', least, numeric, [array_or_list_of_numerics]).
builtin('List handling', greatest, numeric, [array_or_list_of_numerics]).
builtin('List handling', with_least, any, [array_or_list_of_numerics, array_or_list_of_any]).
builtin('List handling', with_greatest, any, [array_or_list_of_numerics, array_or_list_of_any]).

/* These are the ones that are actually used by the parser, so the units have
to be recognizable. Note that if something is down as returning an int for an
int, it will be expected to return a real for a real, etc */

builtin('Arithmetic', sqrt, 1, [1]).
builtin('Arithmetic', log, 1, [1]).
builtin('Arithmetic', log10, 1, [1]).
builtin('Arithmetic', exp, 1, [1]).
builtin('Arithmetic', abs, int, [int]).
builtin('Arithmetic', abs, real, [real]).
builtin('Arithmetic', int, int, [1]).
builtin('Arithmetic', round, int, [1]).
builtin('Arithmetic', ceil, int, [1]).
builtin('Arithmetic', floor, int, [1]).

builtin('Trigonometry', sin, 1, [rad]).
builtin('Trigonometry', cos, 1, [rad]).
builtin('Trigonometry', tan, 1, [rad]).
builtin('Trigonometry', sinh, 1, [1]).
builtin('Trigonometry', cosh, 1, [1]).
builtin('Trigonometry', tanh, 1, [1]).

builtin('Trigonometry', asin, rad, [1]).
builtin('Trigonometry', acos, rad, [1]).
builtin('Trigonometry', atan, rad, [1]).
builtin('Trigonometry', arctan, rad, [1]).

%builtin('Statistics', rand_var, real, [real, real]). Is now macro
builtin('Arithmetic', pow, 1, [1, 1]). /* my c++ does not have int powers */
builtin('Arithmetic', fmod, real, [real, real]).

builtin('Trigonometry', hypot, real, [real, real]).
builtin('Trigonometry', atan2, 1, [real, real]).

builtin('Arithmetic', max, int, [int, int]).
builtin('Arithmetic', max, real, [real, real]).
builtin('Arithmetic', min, int, [int, int]).
builtin('Arithmetic', min, real, [real, real]).

builtin('Model properties', following, a(T), [a(T)]).
builtin('Model properties', following, int, [int]).
builtin('Model properties', preceding, a(T), [a(T)]).
builtin('Model properties', preceding, n(T), [n(T)]). % so it works on count()
builtin('Model properties', preceding, int, [int]).
builtin('Model properties', first, boolean, [a(_T)]).
builtin('Model properties', first, boolean, [int]).
builtin('Model properties', as_number, int, [boolean]).
builtin('Model properties', as_number, int, [a(_T)]).
builtin('Model properties', as_number, int, [n(_T)]). % so it works on count()
builtin('Model properties', as_number, int, [int]).
builtin('Model properties', as_number, 1, [real]). % strip physical units
builtin('Model properties', as_type, a(T), [n(T), int]).
builtin('Model properties', as_type, int, [const_int, int]).
builtin('Model properties', dies_of, boolean, [boolean]).
builtin('Model properties', dies_of, boolean, [real]).
builtin('Model properties', latency, real, [real]).
builtin('Model properties', after, Any, [real, Any]) :- Any = any; value(Any).

builtin('Model properties', print, int, [int, real]).

/* These are recognized by the parser but is not part of the equation
language -- they and the operators are hidden */

%operator(ind_time, real, [const_int]).
%operator(stage_incr, real, [diffs, int, real, real]).
% above now done by parser to insert graph id to identify discontinuity posn
operator(loses, boolean, [real, const_int]).
operator(loses, boolean, [boolean, const_int]).
%operator(choose, boolean, [boolean, boolean, boolean]).
%operator(choose, int, [boolean, int, int]).
%operator(choose, a(T), [boolean, a(T), a(T)]).
%operator(choose, real, [boolean, real, real]).
%operator(choose, uint64_t, [boolean, uint64_t, uint64_t]).
operator(choose, Any, [boolean, Any, Any]) :-
    member(Any, [any, uint64_t]);
    value(Any).
operator(happens, boolean, [Any]) :- Any = any; value(Any).
operator(in_update, Any, [Any]) :- Any = any; value(Any).
operator(rand, real, [real, real]).
operator(seed_rand, uint64_t, [int]).
operator(use_rand, real, [uint64_t]).
operator(cur_phase, real, []).
operator(cur_step, real, []).
operator(delay_for, Any, [class_template(delay, Any), real, Any]) :-
    Any = any; value(Any).
operator(flag_derived_event, Any, [int, Any]) :- Any = any; value(Any).

/* These are handled by the parser but have special buttons to include them so
we do not want them in the function list -- they only appear here so the right
error comes up if they are used with the wrong number of args */

operator(graph, 1, [1]).
operator(table, any, ['[index, ...]']).

%operator(if, any, [[then_clause]). Not needed as macro subber flags errors
operator(then, then_clause, [boolean, else_clause]).
operator(else, else_clause, [Any, Any]) :- Any = any; value(Any).
operator(elseif, else_clause, [Any, then_clause]) :- Any = any; value(Any).

operator(+, int, [int]).
operator(+, real, [real]).
/* operator(++, int, [int]). */
operator(-, int, [int]).
operator(-, real, [real]).

operator(+, int, [int, int]).
operator(+, real, [real, real]).
operator(-, int, [int, int]).
operator(-, real, [real, real]).
operator(*, const_int, [const_int, const_int]).
operator(*, int, [int, int]).
operator(*, 1, [1,1]).
operator(//, int, [int, int]).
operator('%', int, [int, int]).
operator(/, const_ratio, [const_int, const_int]).
operator(/, 1, [1,1]).
operator('&', int, [int, int]).
operator('|', int, [int, int]).
operator('>>', int, [int, int]).
operator('<<', int, [int, int]).

/* Comparison ops need int arg version to avoid unnecessarily constraining
parameters to real (and because everything does) */
operator(^, real, [real, real]).
operator(is, cond_spec, [a(T), a(T)]).
operator(is, cond_spec, [int, int]).
% v6.7: rest were formerly value(Any) but see no need for that
operator(==, boolean, [Any, Any]) :- Any = any; value(Any).
operator('!=', boolean, [Any, Any]) :- Any = any; value(Any).
operator(<, boolean, [Any, Any]) :- Any = any; value(Any).
operator(<=, boolean, [Any, Any]) :- Any = any; value(Any).
operator(>, boolean, [Any, Any]) :- Any = any; value(Any).
operator(>=, boolean, [Any, Any]) :- Any = any; value(Any).
operator(<>, boolean, [Any, Any]) :- Any = any; value(Any).

operator('&&', boolean, [boolean, boolean]).
operator('||', boolean, [boolean, boolean]).
operator(',', boolean, [boolean, boolean]).
operator(';', boolean, [boolean, boolean]).
operator(and, boolean, [boolean, boolean]).
operator(and, cond_spec, [cond_spec, cond_spec]).
operator(or, boolean, [boolean, boolean]).
operator(xor, boolean, [boolean, boolean]).
operator(not, boolean, [boolean]).

value(Any) :-
    % v6.7: int now chosen ahead of boolean
	member(Any, [int, boolean, a(_Enum), real]).
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
/* add_zeros has the mind-numbingly monotonous task of shifting
all the array elements along one so that wooly-minded treehuggers can address
the first element as index 1. To relieve the tedium it also checks that
the list contains only numbers, and returns its (ORIGINAL) dimensions.

Change for 4.8: Don't move the array, just subtract 1 from the indices before
using them. This because people want to integrate their own c++ programs with
Simile's code, so they want arrays starting at 0. */

add_zeros(L, SubId, Step, NL, [Outer | Dims], U) :-
	add_zeros_all(L, SubId, Step, NL, [Outer | Dims], U),
	(Outer > 1, !; % others already checked
	    throw(singlet_array(L, Outer))).

add_zeros(N, SubId, Step, RN, [], U) :-
	decode_number(N, SubId, Step, RN, U).

add_zeros_all([], _,_, [], [0 | _], any).

add_zeros_all([H | T], SubId, Step, [NH | NT], [N | R], U) :-
	add_zeros(H, SubId, Step, NH, R, U0),
	(U0 = real -> U1 = int; U1 = U0), % 0's in list not magic
	add_zeros_all(T, SubId, Step, NT, [M | R], UN),
	% if tail dimensions differ, fail and fall back to choosifying
	(select(U, [U1, UN], [UR]),
	 promote_unit(UR, U), !; % can use p_u because units always numeric
	throw(mismatched_units(list_parts, [[H], T], [U1, UN], compatible))),
	N is M+1.

decode_makearray_subscripts(Dim, [SubId, DestPath, PrevInters, BuildingArrays,
				  Step, Used], DimVals, Duns) :-
    % get_actual_size(SubId, Dim, quoted, _SrcVals, DimVals, Duns), !;
    % above would allow size(multidim) to make multidim array, but too buggy with ETs
    (catch(DimNum is float(Dim), _, fail),
        DimVal is round(DimNum), %allow idx to be float if = to an int
	DimNum is float(DimVal),
        Dun = const_int;	% it is integer now
     make_intermediates(Dim, SubId, [dum], DestPath,_, PrevInters,
				   BuildingArrays, Step, Used, Dun, _MidInters,
				   part_result([], [], _, DimVal)),
     ((\+ number(DimVal); DimVal > 1; Dim = soloarr(_)), !;
          throw(bad_array_size(Dim, DimVal))),
        promote_unit(Dun, const_int)), !, % will be integer later
      [DimVals, Duns] = [[DimVal], [Dun]];
    throw(bad_index_number(Dim, makearray, 16777215)).

create_build_loops([], [], [], _).
create_build_loops([DimVal | DimVals], [Dun | Duns], NewLoops, BDept) :-
    BNewDept is BDept + 1,
    append_atoms(arraybuild, BDept, BuildName),
    create_build_loops(DimVals, Duns, LocalLoops, BNewDept),
    append(LocalLoops, [set(glob(BuildName, _), loop(DimVal, Dun))], NewLoops).

/* Returns expressions for a model's indices, those for outer loops first */
indices_for(Level, [], [], []) :-
    member(Level, [set(_, loop(_,_)), separate(_)]).

indices_for(Sm, Inds, Dims, Origins) :-
    Sm = sm(_,_, Ptr, Spec),
    (Spec = fm_loop(Inds, Dims,_,_),
     length(Dims, N),
     list_of(Sm, N, Origins);
     Spec = vm_loop(N, Dims, Bases,_),
     (N == pop, !,
      Inds = [ind(Ptr, pop)],
      Origins = [Sm];
     length(Dims, Dimty),
      make_ind_exprs(Ptr, Dimty, Inds),
      (Bases = [] -> FlatBases = []; % avoid uninst error in swi
       append(Bases, FlatBases)),
      get_origins(FlatBases, RemOrigins),
      length(RemOrigins, Origty),
      LocalDimty is Dimty - Origty,
      list_of(Sm, LocalDimty, LocalOrigins),
      append(RemOrigins, LocalOrigins, Origins))).

make_ind_exprs(_, 0, []) :- !.
make_ind_exprs(Ptr, N, Inds) :-
    M is N-1,
    make_ind_exprs(Ptr, M, MoreInds),
    append(MoreInds, [ind(Ptr, M)], Inds).

get_origins(Bases, Origins) :-
    suffix([sm(A1, A2, A3, Spec) | MoreSMs], Bases),
    Spec =.. [LoopType, _, [_OD1 | ODims], _,_], !, % fm_loop/vm_loop(...)
        Origin = sm(A1, A2, A3, _),
	(ODims = [], !,
	    RemBases = MoreSMs;
	 ShortSpec =.. [LoopType, _, ODims, _,_],
	    RemBases = [sm(A1, A2, A3, ShortSpec) | MoreSMs]),
	get_origins(RemBases, MOs),
	append(MOs, [Origin], Origins);
    Origins = [].

filter_applicable(Item, Origin, Allowed, Checked) :-
    member(Origin, Allowed) ->
	Checked = [Item];
    Checked = [].
    
revert_bound(n(Type), Type) :- !.

/* might do better to get submodel and use g_a_s to convert */
type_ind(Ind, Type) :-
	var(Ind), !; % for self-referencing explicit inter
	(integer(Ind); Ind = glob(_,_); Ind = _+0;
	    Ind = pop; Ind = records; Ind = pra_bound(_,_)), Type = int;
	Ind = boolean, Type = boolean;
	(ame_gen><dequote(Ind, BareInd) -> true; BareInd = Ind),
	Type = a(BareInd).

make_choose_form([LastElt], _,_, LastElt) :- !.

make_choose_form([Elt | Elts], Ind, N, choose(Ind==N,Elt,Later)) :-
	M is N+1,
	make_choose_form(Elts, Ind, M, Later).

make_choose_form({_Default:LastElt}, _,_, LastElt).
make_choose_form({Att:Val, Elts}, Ind, B, choose(Ind==NumAtt,Val,Later)) :-
        B = AnIndex-SubId-DimType,
	enum_type_ref(Att, SubId, quoted, NumAtt, IndDimType, _),
	(IndDimType = DimType, !;
	 throw(mismatched_units(attributes, {AnIndex:'...', Att:Val, Elts}, (DimType, IndDimType), (a('ET'), a('ET'))))),
	make_choose_form({Elts}, Ind, B, Later).


/* If the source is in submodels that the dest is not, this copies their loops
(because if there are two refs to it the loops might be different for each
copy_extras(Source, Dest, Extras) :-
	append(Spare, Common, Source),
	suffix(Common, Dest), !,
	copy_term(Spare, Extras).

This determines what happens when arrays of different dimensions are
combined. Originally, each element of the shallower array was taken as an array
itself to make it the same dimensionality as the deeper one. e.g.
[1,2] + [[0,0],[0,0]] = [[1,1],[2,2]]

I then decided that the whole of the shallower array should be multiplied to
match the dimensions of the deeper one, e.g.,
[1,2] + [[0,0],[0,0]] = [[1,2],[1,2]]
and boldly attempted to achieve this by swapping the H1 and H2 with
T1 and T2 in the following routine...however this didn't work, I also had to
(obviously) change the way the equation was parsed so the shallower array's
dimensions matched the inner rather than outer dims of the deeper
array (see combine_dims in module dialogue).

I have now swapped them back on the basis that (a) if a modeller wants
the whole shallower array duplicated they can DIY with an explicit
makearray, and that the user guide (which I can't be bothered
changing) describes it the former way...

combine_paths(C1, C2, C) :-
	permutation([C1, C2], [C, []]), !;
	% next two lines (and last) had H and T swapped
	append(H1, T1, C1),
	    append(H2, T2, C2),
	    (T1 = T2, T = T2;
	    \+ ((member(Loop, T1); member(Loop, T2)),
		   loops(Loop)),
		merge_lists(T1, T2, T)),
	    \+ T = [], !,
	    combine_paths(H1, H2, H),
	    append(H, T, C).

2012: have to redo above so it cannot unify submodel opens where the
parent pointers are distinct */

combine_paths(C1, C2, C) :-
	permutation([C1, C2], [C, []]), !;
	% next two lines (and last) had H and T swapped
	append(H1, T1, C1),
	    append(H2, T2, C2),
	    (all(inters, same_context, [build(T1), build(T2)]), T = T2;
	    \+ ((member(Loop, T1); member(Loop, T2)),
		   loops(Loop)),
		merge_contexts(T1, T2, T)),
	    \+ T = [], !,
	    combine_paths(H1, H2, H),
	    append(H, T, C).

merge_contexts([], L, L).

merge_contexts([J | K], L, M) :-
	merge_contexts(K, L, N),
	(member(H, N),
	    same_context(H, J), !,
	    M = N;
	M = [J | N]).

same_context(C1, C2) :-
	\+ (C1 = sm(_, P1, _, L1),
	    C2 = sm(_, P2, _, L),
	    % do not allow integer index to unify with free var --
	    % breaks [arr]+[0,element([arr],1)]
	    (L1 = fm_loop(S1, _,_,_),
		L = fm_loop(S, _,_,_),
%		nth(N, S1, I1),
%		nth(N, S, I),
%		permutation([I1, I], [Ia, Ib-1]),
%		var(Ia), integer(Ib);
		\+ S1 == S;
	    L = L1,
	    \+ L = vm_loop(_,_,_,_), % pointers meaningless -- syntax check
	    \+ P1 == P2)),
	C1 = C2.

% slightly different version for args of element()

special_combine_paths(Datum, Index, Delayed, Joint) :-
	break_at_last_loop(Index, IInside, ILoop, IOutside),
	break_at_last_loop(Datum, DInside, DLoop, DOutside),
	\+ DLoop = [sm(_,_,_, vm_retrieve(_,_,_)) | _], !,
	    DLoop = ILoop,
	    append(DOutside, Delayed, AllDelayed),
 	    special_combine_paths(DInside, IInside, AllDelayed, InJoint),
	    append([InJoint, ILoop, IOutside], Joint);
	append([Datum, Delayed, Index], Joint).
	
%break_at_last_loop(SubLoops, TailLoops, SumLoop, ItemLoops) :-
%	append(TailLoops, [SumLoop | ItemLoops], SubLoops),
%	loops(SumLoop),
%	\+ (member(OtherLoop, ItemLoops), loops(OtherLoop)).

break_at_last_loop(SubLoops, TailLoops, SumLoop, ItemLoops) :-
	append(AllLoops, ItemLoops, SubLoops),
	\+ (member(OtherLoop, ItemLoops), loops(OtherLoop)),
	append(TailLoops, SumLoop, AllLoops),
	(SumLoop = [Iterator];
	 append([sm(_,_,_, vm_retrieve(_,_,_)) | Opens], [Iterator], SumLoop),
	 \+ (member(OtherLoop, Opens),
	     loops(OtherLoop),
	     \+ OtherLoop = sm(_,_,_, vm_retrieve(_,_,_)))),
	loops(Iterator).

/* Combine contexts. Takes a source context, a context in which a number
of other sources are being assigned to the destination and a dest
context, and returns a context in which the new source can be assigned
as well. */

combine_contexts(NS, PS, D, CS) :-
	get_model_and_loops(NS, D, NL, NP),
	get_model_and_loops(PS, D, PL, PP),
	longest_path([NP, PP], CP),
	combine_paths(NL, PL, CL),
	append(CL, CP, CS).

longest_path([], []).

longest_path([Path | Rest], Longest) :-
	longest_path(Rest, Long),
	(suffix(Path, Long), !, Longest = Long;
	    suffix(Long, Path), Longest = Path).

% Old make_all_intermediates and combine_subexp_results functions
% together -- note that for functions in general, DestPath was
% copy_termed before passing to combine_whatever because of pointer
% instantiation problems. Might need to reinstate...

make_subexps([],_,_,_,_, I, _,_,_, [], I, [], FC, FC, [], [], []).

make_subexps([Source | Components], SubId, Target, DestPath,
	     Swaps, PrevInters, BuildingArrays, Step, Used,
	     [Unit | UnitList], NewInters,
	     [Name | MoreATs], FunctionContext, NewContext,
	     NewSetup, NewArgs, [NewRef | Comps]) :-
	(nonvar(Name), % Supply actual node name in fragment instance
	 % Should use 2nd arg for dim matching somehow
	    (setof(InComp, with_capt(InComp, _, SubId, Name), [VisDestId]) ->
		m_update><add_implicit_function(VisDestId, DestId);
	      throw(input_name_deref_fail));
	  var(Name),
	    DestId = SubId),
% terms must be done in right order to match right submodels in instantiation
	make_intermediates(Source, DestId, Target, 
			   DestPath, Swaps, PrevInters, BuildingArrays, 
			   Step, Used, Unit, LastInters,
			   part_result(SourceContext, Setup, Args, NewRef)),
	make_subexps(Components, SubId, Target, DestPath, Swaps,
		     LastInters, BuildingArrays, Step, Used,
		     UnitList, NewInters,
		     MoreATs, FunctionContext, 
		     OldContext, OldSetup, OldArgs, Comps),
/* Old version: got dims from metadata
	(nonvar(ADs),
	    reverse(ADs, InnerFirst),
	    (\+ describes_unit(AG, Unit),
		throw(mismatched_units(macro, Source, Unit, AG));
	      promote_unit(Unit, AU),
		value(AU));   % this needs retried if next input higher
	  var(ADs),
	    ADs = []),
	...now, if a named input, read dims from it */
	(nonvar(Name) ->
	    m_update><get_av_pair(VisDestId, 0, units, OldU),
	    m_update><analyze_array(OldU, _OldUnits, NeededDims),
	    length(NeededDims, N),
	    length(NeededLoops, N),
	    get_model_and_loops(SourceContext, DestPath, Loops, Model),
	    (append(SpareLoops, NeededLoops, Loops), !;
		throw(fragment_arg_needs_more_dims)),
	    append(SpareLoops, Model, UseContext),
	    % now set up input node
	    get_dims_from_loops(NeededLoops, UsingDims, _),
	    promote_unit(Unit, CheckableUnit),
	    \+ member(CheckableUnit, [const_int, const_ratio]),
	    m_update><build_array(CheckableUnit, UsingDims, NewU),
	    /* pick_elt_from(Source, SpareLoops, SourceElt),
				% wrap in element(..)
	    m_update><add_parameter(DestId, 0, value, SourceElt),
	    would be wrong because params have been substituted --
	    add a keyword instead */
	    FormParam = formal_parameter(SpareLoops, BuildingArrays),
	    m_update><add_parameter(DestId, 0, value, FormParam),
	    m_update><add_parameter(DestId, 0, units, NewU),
	    event><spread_colour(VisDestId, dims);
	  UseContext = SourceContext),
	(combine_contexts(UseContext, OldContext, DestPath, NewContext), !;
	    throw(cannot_combine_argument_dimensions([Source | Components]))),
	append(OldSetup, Setup, NewSetup),
	append(OldArgs, Args, NewArgs).

	/* think about using all for this -- only cumulative inters is hard
make_all_intermediates([],_,_,_,_, I, _,_,_, [], I, []).

make_all_intermediates([Source | Components], SubId, Target, DestPath,
		       Swaps, PrevInters, BuildingArrays, Step, Used,
		       [Unit | UnitList], NewInters, [Result | ResultList]) :-
	make_intermediates(Source, SubId, Target, 
			   DestPath, Swaps, PrevInters, BuildingArrays, 
			   Step, Used, Unit, NextInters, Result),
	make_all_intermediates(Components, SubId, Target, DestPath, Swaps,
			       NextInters, BuildingArrays, Step, Used,
			       UnitList, NewInters, ResultList).



combine_subexp_results: Takes a list of sets of possible contexts (and
other result information) and tries to make a single context for all of them.

Functions that must be evaluated at setup must get their own temporary
variables, so they are not allowed here. It may be that the whole
expression gets evaluated only at init time in which case this is unnecessary,
but there is no way to tell yet.

combine_subexp_results(_, [], [], FunctionContext, FunctionContext, [], [], []).

combine_subexp_results(DestPath,
		       [part_result(SourceContext, Setup, Args, NewRef)
		       | ResultList], [data(_,_, AU, ADs) | MoreATs],
		       FunctionContext,
		       NewContext, NewSetup, NewArgs,
		       [NewRef | Comps]) :-
	combine_subexp_results(DestPath, ResultList, MoreATs, FunctionContext, 
			     OldContext, OldSetup, OldArgs, Comps),
	(\+ ADs = [], !; ADs = []), % set to [] if var
	combine_contexts(SourceContext, OldContext, DestPath, ADs, NewContext),
	append(OldSetup, Setup, NewSetup),
	append(OldArgs, Args, NewArgs).
        cannot merge because paths in made_ins must be kept separate */

change_constituent(switch(All, Bit, NewBit), Old, New, 0) :-
	Old = Bit, !,
	    New = NewBit;
	\+ Old = All.

just_inputs(All, param(arr(_, Name, _), _,_,_,_), _, 0) :-
	member(Name, All).
	    
add_extra_dependencies(OldCon, NewCon, VarList, FullList) :-
/* Now if I come out of any generated submodels, add a dependency on the generator
function...similarly a dependemcy on time for any population submodels */

        (setof(Sm, has_extras(OldCon, NewCon, Sm), Exited); Exited = []),
	wait_for_submodels(Exited, WaitList),
	append(WaitList, VarList, FullList).

contains_something(Property, Expr, Backgnd) :-
	replace_subexps(Expr, inters, Property, Backgnd, top_down, [_ | _], _).

/* Changeable subexps are those whose value can change even if their
arguments stay the same. last(_) is in here because the 'last' value of a
constant is zero on the first evaluation step, value of the constant
thereafter.
All randoms are now changeable because the const versions are defined as
macros using at_init(). */

changeable(_, Subexp, _, 0) :-
	random(_, Subexp, _, 0);
	nonvar(Subexp),
	Subexp =.. [Functor | _],
	(member(Functor, [time, dt, cur_phase, cur_step, last, loses,
			  check_limit]);
		sample(Functor)).

/* do_once is the opposite: value must stay the same even if the args change,
though the modeller has probably erred if they do -- except for init_time,
which is actually the same function as time but this makes sure it is only
evaluated when the model is created.

do_once(_, rand_const(Lo, Hi), rand_var(Lo, Hi), 0).
%do_once(_, init_time(N), ind_time(N), 0).

individuates refers to a function such as rand_const or index, which gives
a different value for each submodel instance in which it is called, and
hence must be called in the destination context. Ind_time(_) is here cos
in a variable membership submodel, instances are initialized at different
times. last(_) similarly? -- even if the args are the same the results are
different if one is brand new and the other not! Some things like randoms
and place_in will also individuate over makearray elements. 

I don't think we've done anything in contexts higher than dest for a while */

individuates_instances(InterDefs, Subexp, _, 0) :-
	individuates_elements(InterDefs, Subexp, _,_);
	nonvar(Subexp),
	member(Subexp, [channel_is(_), at_phase(_,_), index(_)]).
% at_phase/1 does not, because membership not changed on subphase

individuates_elements(InterDefs, Subexp, _, 0) :-
	random(_, Subexp, _,_);
	nonvar(Subexp),
	(Subexp = place_in(_);
	  member(instance(internal, _, Subexp, _, _-Dims),
		 InterDefs),
	  \+ Dims = []). % refers to inter with multiple vals

random(_, Subexp, _, 0) :-
	nonvar(Subexp),
	Subexp =.. [Functor | _],
	(member(Functor, [rand, use_rand]);
	    sample(Functor)).

/* wait_for_submodels/2
This adds the given property of any submodels from which we take values
to the list of things that must be waited for before evaluating a node.
Sure it's trivial now -- used to be tricky when only exotic submodels had
enumerate instructions.  */

wait_for_submodels([], []).

wait_for_submodels([Level | AlsoExited], Waits) :-
	((member(Level, [sm(MM, _,_, vm_loop(_,_,_,_)), % variable membership
			set(_, loop(pra_bound(_, MM), _))]); % by record
	  Level = sm(MM, _,_, fm_loop(_,_,al_action(Al, _), _)),
	      nonvar(Al)), !, % iteration submodel
	    (outside(MM, Model) -> true; MM = Model),
	 Waits = [enumerate(Model) | Others];
	Waits = Others),
	wait_for_submodels(AlsoExited, Others).

add_condition_to_context(make(Fx, R, C, S, A), [CondCtxt, CondArgs, Cond],
			 make(Fx, AllR, CPl, S, A)) :-
	append(CondArgs, R, AllR),
	combine_contexts(CondCtxt, C, [], JointC),
	append(ForFill, CondCtxt, JointC),
	append(ForFill, [cond_section(Cond) | CondCtxt], CPl).

%pointer_from([], ''). % was 'this' -- why? '' makes locals for event procs.
pointer_from([], this). % needed for tcl exec. Events no longer procs?
pointer_from([sm(_,_, Ptr, _) | _], Ptr).

pointer_to([], '').
pointer_to(Path, Ptr) :-
	suffix([sm(_, Ptr, _,_) | Tops], Path),
	\+ member(sm(_,_,_,_), Tops), !.

make_inds_for([], [], [], []).

make_inds_for([Bound | RB], [Dim | RD], Sets, [Ind | RI]) :-
	(Bound == var, !,
	    Level = sm(_,_,_, vm_loop(_,_,_,_));
	Level = set(Ind, loop(Bound, Dim))),
	make_inds_for(RB, RD, RX, RI),
	append(RX, [Level], Sets).

get_dims_from_loops(Loops, Dims, Inds) :-
    get_dims_from_loops(Loops, Dims, _Types, Inds).

get_dims_from_loops([], [], [], []).

get_dims_from_loops(Loops, Dims, Types, Inds) :-
	append(InnerLoops, [Loop], Loops),
	(Loop = set(Ind, loop(Dim, Bound)),
	 (nonvar(Bound), Bound = n(Type);
	  nonvar(Dim), Dim = pra_bound(_, _), Type = records;
	  Type = Dim), !,
	    Dims = [Dim | RDims],
	    Types = [Type | RTypes],
	    Inds = [Ind | RInds];
	 loops(Loop), !, % any other looping construct we might invent
	    Dims = [var | RDims],
	    Types = [var | RTypes],
	    Inds = [none | RInds];
	 Dims = RDims,
	    Types = RTypes,
	    Inds = RInds),
	get_dims_from_loops(InnerLoops, RDims, RTypes, RInds).

loops(set(_, loop(_,_))).
loops(sm(_,_,_, vm_loop(Dims,_,_,_))) :- \+ Dims == start_only.
loops(sm(_,_,_, vm_retrieve(_,_,_))).
loops(sm(_,_,_, nbrs)).
loops(cond_section(_)).
loops([sm(_,_,_,_)|_]). % a flattened list

get_model_and_loops(Context, Dest, Loops, Base) :-
	append(Loops, Base, Context),
	get_model(Dest, Base).
%	(append(A, [sm(OM, B, C, D) | E], LLoops), outside(OM, M) ->
%	    append(A, [sm(M, B, C, D) | E], Loops); Loops = LLoops), !.

remove_outside_refs(LLoops, Loops) :-
    substitute(sm(outside(A), B,C,D), LLoops, sm(A,B,C,D), Loops).

outside(O, I) :-
    nonvar(O), O = outside(I).
    
get_model(Context, Path) :-
	suffix(Path, Context),
	    Path = [sm(_,_,_,_) | _], !;
	Path = [].

has_extras(Path1, Path2, Submodel) :-
	Submodel = sm(_,_,_,_),
	member(Submodel, Path1),
	\+ member(Submodel, Path2).
